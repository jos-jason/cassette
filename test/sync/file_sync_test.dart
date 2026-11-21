import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/data/file_store.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/library/relink.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/file_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'sync_harness.dart';

/// Records what was sent, in order.
class RecordingBackend extends MemorySyncBackend {
  final sent = <String>[];

  @override
  Future<void> uploadFile(String sha256, File file, {void Function(int bytes)? onBytes, bool Function()? cancelled}) {
    sent.add(sha256);
    return super.uploadFile(sha256, file, onBytes: onBytes, cancelled: cancelled);
  }
}

/// Audio and pictures between devices, by hash (plan §3).
void main() {
  late Directory tmp;
  late RecordingBackend backend;
  late Device phone, mac;
  late FileStore phoneStore, macStore;
  late FileSync phoneFiles, macFiles;
  var time = DateTime.utc(2026, 11, 20, 9);
  var onMobile = false;
  var wifiOnly = false;
  var paused = false;
  var excluded = <String>{};

  final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('file_sync');
    backend = RecordingBackend();
    time = DateTime.utc(2026, 11, 20, 9);
    onMobile = wifiOnly = paused = false;
    excluded = {};
    phone = Device('phone', backend, now: () => time);
    mac = Device('mac', backend, now: () => time);
    phoneStore = FileStore(Directory(p.join(tmp.path, 'phone'))..createSync());
    macStore = FileStore(Directory(p.join(tmp.path, 'mac'))..createSync());
    phoneFiles = FileSync(
      repo: phone.repo,
      store: phoneStore,
      backend: backend,
      now: () => time,
      wifiOnly: () => wifiOnly,
      mobileDataOnly: () async => onMobile,
      excluded: () => excluded,
      paused: () => paused,
    );
    macFiles = FileSync(repo: mac.repo, store: macStore, backend: backend, now: () => time, mobileDataOnly: () async => false);
  });

  tearDown(() async {
    phoneFiles.dispose();
    macFiles.dispose();
    await phone.close();
    await mac.close();
    await tmp.delete(recursive: true);
  });

  /// A book with [parts] audio files of the given sizes on the phone, and
  /// a picture.
  Future<List<String>> addBook(String id, List<int> parts, {bool withArt = true}) async {
    await phone.repo.saveBook(book(id));
    final files = <BookFile>[];
    for (final (i, size) in parts.indexed) {
      final rel = phoneStore.managedPath(id, i, '$i.mp3');
      final f = phoneStore.managedFile(rel);
      await f.parent.create(recursive: true);
      await f.writeAsBytes(List.generate(size, (n) => (n * 7 + i + id.length) % 251));
      files.add(BookFile(id: '$id-$i', bookId: id, ordinal: i, fileName: '$i.mp3', sizeBytes: size, localPath: rel, duration: const Duration(hours: 1)));
    }
    await phone.repo.saveBookFiles(id, files);
    if (withArt) {
      final (hash, rel) = await phoneStore.saveArt(png);
      await phone.repo.saveArt(BookArt(bookId: id, kind: ArtKind.embedded, sha256: hash, localPath: rel));
    }
    return [for (final f in files) await hashOf(phoneStore.audioFile(f)!)];
  }

  Future<void> syncBoth() async {
    await phone.sync();
    await mac.sync();
    await phone.sync();
  }

  test('audio is hashed, then sent once: pictures first, then audio smallest first', () async {
    final hashes = await addBook('b', [300, 100]);
    await phoneFiles.run();
    final (artHash, _) = await phoneStore.saveArt(png);
    expect(backend.sent, [artHash, hashes[1], hashes[0]]);
    expect(backend.files.keys.toSet(), {artHash, ...hashes});
    expect((await phone.repo.getBookFiles('b')).map((f) => f.sha256), hashes);
    expect(phoneFiles.status.value, const FileSyncStatus());

    backend.sent.clear();
    await phoneFiles.run();
    expect(backend.sent, isEmpty, reason: 'the backend has them already');
  });

  test('the same file under two books is sent once', () async {
    await addBook('b1', [50], withArt: false);
    await addBook('b2', [50], withArt: false);
    await phoneFiles.run();
    expect(backend.sent, hasLength(1));
  });

  test('another device gets the picture, then downloads the audio and can play it', () async {
    final hashes = await addBook('b', [300, 100]);
    await phoneFiles.run();
    await syncBoth();

    await macFiles.run();
    final art = (await mac.repo.getArt('b')).single;
    expect(art.localPath, isNotNull);
    expect(await macStore.artFile(art.localPath!).readAsBytes(), png);

    expect(await AudioChecker(macStore).missing([(await mac.repo.getBook('b'))!], {'b': await mac.repo.getBookFiles('b')}), {'b'});
    expect(await macFiles.canDownload((await mac.repo.getBook('b'))!), isTrue);
    expect(await macFiles.downloadBook((await mac.repo.getBook('b'))!), isNull);

    final files = await mac.repo.getBookFiles('b');
    expect([for (final f in files) await hashOf(macStore.audioFile(f)!)], hashes);
    expect((await mac.repo.getBook('b'))!.audioStatus, AudioStatus.local);
    expect(await AudioChecker(macStore).missing([(await mac.repo.getBook('b'))!], {'b': files}), isEmpty);
    expect(macFiles.progress.value, isEmpty);
    // Nothing about where the files are went into the change log.
    await mac.sync();
    await phone.sync();
    expect((await phone.repo.getBookFiles('b')).first.localPath, phoneStore.managedPath('b', 0, '0.mp3'));
  });

  test('a book that hasn\'t been sent can\'t be downloaded, and says so', () async {
    await addBook('b', [100]);
    await syncBoth(); // Hashes aren't known yet: nothing's been through FileSync.
    final b = (await mac.repo.getBook('b'))!;
    expect(await macFiles.canDownload(b), isFalse);
    expect(await macFiles.downloadBook(b), contains('hasn\'t reached the sync folder'));

    await phoneFiles.run();
    await syncBoth();
    expect(await macFiles.canDownload(b), isTrue);
  });

  test('a file that doesn\'t match its hash is refused, and not kept', () async {
    await addBook('b', [100], withArt: false);
    await phoneFiles.run();
    await syncBoth();
    final sha = backend.files.keys.single;
    backend.files[sha] = List.filled(100, 9);
    final b = (await mac.repo.getBook('b'))!;
    expect(await macFiles.downloadBook(b), contains('didn\'t arrive completely'));
    final f = (await mac.repo.getBookFiles('b')).single;
    expect(f.localPath, isNull);
    expect(macStore.managedFile(macStore.managedPath('b', 0, '0.mp3')).existsSync(), isFalse);
    expect(File('${macStore.managedFile(macStore.managedPath('b', 0, '0.mp3')).path}.part').existsSync(), isFalse);
  });

  test('mobile data: audio waits for Wi-Fi (pictures go), unless asked', () async {
    await addBook('b', [100]);
    wifiOnly = true;
    onMobile = true;
    await phoneFiles.run();
    expect(backend.files, hasLength(1), reason: 'only the picture');
    expect(phoneFiles.status.value.phase, FilePhase.waiting);
    expect(phoneFiles.status.value.why, 'Waiting for Wi-Fi');
    expect(phoneFiles.status.value.filesLeft, 1);

    onMobile = false;
    await phoneFiles.run();
    expect(backend.files, hasLength(2));

    // Downloading waits too, until asked.
    await syncBoth();
    onMobile = true;
    wifiOnly = true;
    final lone = FileSync(repo: mac.repo, store: macStore, backend: backend, wifiOnly: () => true, mobileDataOnly: () async => true);
    final b = (await mac.repo.getBook('b'))!;
    expect(await lone.downloadBook(b), contains('wait for Wi-Fi'));
    expect(await lone.downloadBook(b, anyNetwork: true), isNull);
    lone.dispose();
  });

  test('paused and excluded books aren\'t sent', () async {
    await addBook('b1', [100], withArt: false);
    await addBook('b2', [200], withArt: false);
    excluded = {'b2'};
    paused = true;
    await phoneFiles.run();
    expect(backend.files, isEmpty);
    expect(phoneFiles.status.value.why, 'Paused');
    paused = false;
    await phoneFiles.run();
    expect(backend.files, hasLength(1));
    expect(backend.files.values.single, hasLength(100));
  });

  test('after a failure it waits longer each time, and Sync now doesn\'t wait', () async {
    await addBook('b', [100], withArt: false);
    backend.failWith = const SocketException('down');
    await phoneFiles.run();
    expect(phoneFiles.status.value.phase, FilePhase.failing);
    expect(phoneFiles.status.value.retryAt, time.add(const Duration(seconds: 30)));
    backend.failWith = null;

    await phoneFiles.run();
    expect(backend.files, isEmpty, reason: 'still waiting');
    time = time.add(const Duration(seconds: 31));
    backend.failWith = const SocketException('down');
    await phoneFiles.run();
    expect(phoneFiles.status.value.retryAt, time.add(const Duration(minutes: 1)));
    backend.failWith = null;
    await phoneFiles.run(force: true);
    expect(backend.files, hasLength(1));
    expect(phoneFiles.status.value.phase, FilePhase.idle);
  });

  test('a file that changed since it was hashed isn\'t sent under the old name', () async {
    await addBook('b', [100], withArt: false);
    await phoneFiles.run();
    backend.files.clear();
    await phoneStore.managedFile(phoneStore.managedPath('b', 0, '0.mp3')).writeAsBytes([1, 2, 3]);
    await phoneFiles.run();
    expect(backend.files, isEmpty);
  });

  test('files nothing uses are cleared after 90 days, once a day at most', () async {
    await addBook('b', [100], withArt: false);
    await phoneFiles.run();
    backend.files['f' * 64] = [1];
    backend.storedAt['f' * 64] = time;
    time = time.add(const Duration(days: 60));
    await phoneFiles.run(); // sweeps, too soon
    expect(backend.files, hasLength(2));
    time = time.add(const Duration(days: 31));
    await phoneFiles.run();
    expect(backend.files.keys, isNot(contains('f' * 64)));
    expect(backend.files, hasLength(1), reason: 'the book\'s audio is still wanted');
  });

  test('a copy that stopped carries on from the part, in a real folder', () async {
    final folder = Directory(p.join(tmp.path, 'folder'))..createSync();
    final disk = FolderSyncBackend(folder, 'phone');
    final file = File(p.join(tmp.path, 'big.bin'));
    final bytes = List.generate(100000, (n) => n % 253);
    await file.writeAsBytes(bytes);
    final sha = await hashOfFile(file);
    await Directory('${folder.path}/blobs').create();
    await File('${folder.path}/blobs/$sha.part').writeAsBytes(bytes.sublist(0, 40000));
    expect(await disk.hasFile(sha), isFalse);

    var counted = 0;
    await disk.uploadFile(sha, file, onBytes: (n) => counted += n);
    expect(counted, 100000, reason: 'counts what was already there');
    expect(await disk.hasFile(sha), isTrue);
    expect(await File('${folder.path}/blobs/$sha').readAsBytes(), bytes);
    expect(File('${folder.path}/blobs/$sha.part').existsSync(), isFalse);
    expect((await disk.listFiles()).single.size, 100000);

    // And a stopped download.
    final part = File(p.join(tmp.path, 'got.part'));
    await part.writeAsBytes(bytes.sublist(0, 70000));
    await disk.downloadFile(sha, part);
    expect(await hashOfFile(part), sha);

    expect(disk.downloadFile('0' * 64, part), throwsA(isA<SyncFileMissing>()));
    await disk.deleteFile(sha);
    expect(await disk.hasFile(sha), isFalse);
  });

  test('cancelling a copy stops it, and the part is kept for next time', () async {
    final folder = Directory(p.join(tmp.path, 'folder2'))..createSync();
    final disk = FolderSyncBackend(folder, 'phone');
    final file = File(p.join(tmp.path, 'big2.bin'));
    await file.writeAsBytes(List.filled(2000000, 5));
    final sha = await hashOfFile(file);
    var chunks = 0;
    await expectLater(
      disk.uploadFile(sha, file, onBytes: (_) => chunks++, cancelled: () => chunks >= 2),
      throwsA(isA<FileTransferCancelled>()),
    );
    expect(await disk.hasFile(sha), isFalse);
    expect(File('${folder.path}/blobs/$sha.part').existsSync(), isTrue);
  });

  test('removing a download keeps the book, only when it can come back', () async {
    await addBook('b', [100], withArt: false);
    final own = (await phone.repo.getBook('b'))!;
    expect(await phoneFiles.removeDownload(own), isFalse, reason: 'not in the folder yet: the only copy');
    expect(phoneStore.managedFile(phoneStore.managedPath('b', 0, '0.mp3')).existsSync(), isTrue);

    await phoneFiles.run();
    await syncBoth();
    final b = (await mac.repo.getBook('b'))!;
    expect(await macFiles.downloadBook(b), isNull);
    expect(await macFiles.removeDownload(b), isTrue);
    expect((await mac.repo.getBook('b'))!.audioStatus, AudioStatus.remoteOnly);
    expect((await mac.repo.getBookFiles('b')).single.localPath, isNull);
    expect(macStore.managedFile(macStore.managedPath('b', 0, '0.mp3')).existsSync(), isFalse);
    expect(await macFiles.downloadBook(b), isNull, reason: 'and it comes back');
  });
}

Future<String> hashOf(File f) => hashOfFile(f);
