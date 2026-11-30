import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/data/file_store.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:cassette/sync/file_sync.dart';
import 'package:cassette/sync/pocketbase/blob_transfer.dart';
import 'package:cassette/sync/pocketbase/pb_account.dart';
import 'package:cassette/sync/pocketbase/pb_client.dart';
import 'package:cassette/sync/pocketbase/pocketbase_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'blob_transfer_test.dart' show FakePocketBase;
import 'sync_harness.dart';

/// Audio and pictures through PocketBase, behind the same file calls the
/// folder has (plan §3). The server is the in-memory one from the blob
/// tests; the tests at the bottom use a real one when CASSETTE_PB_* is set.
void main() {
  const chunk = 1000;
  late Directory dir;
  late FakePocketBase pb;
  late Uint8List bytes;
  late File source;
  late String sha;

  PocketBaseBackend backend({int parallel = 3}) => PocketBaseBackend(pb.client(),
      retryDelay: Duration.zero, blobs: BlobTransfer(pb.client(), chunkSize: chunk, parallel: parallel, retryDelay: Duration.zero));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pb_files');
    pb = FakePocketBase();
    bytes = Uint8List.fromList(List.generate(10500, (i) => (i * 31 + i ~/ 7) & 0xFF)); // 11 chunks
    source = File('${dir.path}/book.m4b')..writeAsBytesSync(bytes);
    sha = await hashOfFile(source);
  });
  tearDown(() => dir.delete(recursive: true));

  test('send, ask, list, fetch, delete; byte counts add up', () async {
    final b = backend();
    expect(await b.hasFile(sha), isFalse);
    var sent = 0;
    await b.uploadFile(sha, source, onBytes: (n) => sent += n);
    expect(sent, bytes.length);
    expect(await b.hasFile(sha), isTrue);

    final listed = await b.listFiles();
    expect(listed.single.sha256, sha);
    expect(listed.single.size, bytes.length);
    expect(listed.single.modified, DateTime.utc(2026, 11, 20, 10));

    final part = File('${dir.path}/got.part');
    var got = 0;
    await b.downloadFile(sha, part, onBytes: (n) => got += n);
    expect(got, bytes.length);
    expect(part.readAsBytesSync(), bytes);

    await b.deleteFile(sha);
    expect(await b.hasFile(sha), isFalse);
    expect(pb.chunks, isEmpty);
    expect(await b.listFiles(), isEmpty);
    await b.deleteFile(sha); // already gone: fine
  });

  test('a stopped upload keeps its chunks, and the next try sends only the rest', () async {
    final b = backend(parallel: 1);
    var calls = 0;
    await expectLater(b.uploadFile(sha, source, cancelled: () => ++calls > 4), throwsA(isA<FileTransferCancelled>()));
    expect(await b.hasFile(sha), isFalse, reason: 'not complete');
    final kept = pb.chunks.length;
    expect(kept, inInclusiveRange(1, 10));

    var sent = 0;
    await b.uploadFile(sha, source, onBytes: (n) => sent += n);
    expect(sent, bytes.length, reason: 'counts what was already there');
    expect(pb.chunks, hasLength(11));
    expect(await b.hasFile(sha), isTrue);
  });

  test('a stopped download carries on from its part', () async {
    final b = backend(parallel: 1);
    await b.uploadFile(sha, source);
    final part = File('${dir.path}/got.part');
    var calls = 0;
    await expectLater(b.downloadFile(sha, part, cancelled: () => ++calls > 4), throwsA(isA<FileTransferCancelled>()));
    expect(part.lengthSync(), greaterThan(0));
    expect(part.lengthSync(), lessThan(bytes.length));
    await b.downloadFile(sha, part);
    expect(part.readAsBytesSync(), bytes);
  });

  test('a file that isn\'t there, or doesn\'t match its hash, is "not all there"', () async {
    final b = backend();
    await expectLater(b.downloadFile('0' * 64, File('${dir.path}/x.part')), throwsA(isA<SyncFileMissing>()));

    await b.uploadFile(sha, source);
    // The record claims another hash than the bytes have.
    final wrong = 'a' * 64;
    pb.blobs.values.single['sha256'] = wrong;
    final part = File('${dir.path}/y.part');
    await expectLater(b.downloadFile(wrong, part), throwsA(isA<SyncFileMissing>()));
    expect(part.existsSync(), isFalse, reason: 'a part that doesn\'t check out is thrown away');
  });

  test('another device gets the picture and the audio through the server, and clearing works', () async {
    var time = DateTime.utc(2026, 11, 20, 9);
    final meta = MemorySyncBackend();
    final phone = Device('phone', meta, now: () => time);
    final mac = Device('mac', meta, now: () => time);
    final phoneStore = FileStore(Directory(p.join(dir.path, 'phone'))..createSync());
    final macStore = FileStore(Directory(p.join(dir.path, 'mac'))..createSync());
    final phoneFiles = FileSync(repo: phone.repo, store: phoneStore, backend: backend(), now: () => time, mobileDataOnly: () async => false);
    final macFiles = FileSync(repo: mac.repo, store: macStore, backend: backend(), now: () => time, mobileDataOnly: () async => false);

    await phone.repo.saveBook(book('b'));
    final rel = phoneStore.managedPath('b', 0, '0.mp3');
    await phoneStore.managedFile(rel).parent.create(recursive: true);
    await phoneStore.managedFile(rel).writeAsBytes(bytes);
    await phone.repo.saveBookFiles('b', [BookFile(id: 'f', bookId: 'b', ordinal: 0, fileName: '0.mp3', sizeBytes: bytes.length, localPath: rel)]);
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);
    final (artHash, artRel) = await phoneStore.saveArt(png);
    await phone.repo.saveArt(BookArt(bookId: 'b', kind: ArtKind.embedded, sha256: artHash, localPath: artRel));

    await phoneFiles.run();
    expect(pb.blobs.values.map((x) => x['sha256']).toSet(), {sha, artHash});
    expect(phoneFiles.status.value, const FileSyncStatus());
    expect(await phoneFiles.spaceUsed(), bytes.length + png.length);

    await phone.sync();
    await mac.sync();
    await macFiles.run();
    final art = (await mac.repo.getArt('b')).single;
    expect(await macStore.artFile(art.localPath!).readAsBytes(), png);
    final onMac = (await mac.repo.getBook('b'))!;
    expect(await macFiles.downloadBook(onMac), isNull);
    final f = (await mac.repo.getBookFiles('b')).single;
    expect(await macStore.audioFile(f)!.readAsBytes(), bytes);

    // Unused for 90 days, a file goes; one still in use stays.
    pb.blobs.values.firstWhere((x) => x['sha256'] == sha)['updated'] = '2026-01-01 00:00:00.000Z';
    final stray = Uint8List.fromList(List.filled(50, 7));
    final strayFile = File('${dir.path}/stray')..writeAsBytesSync(stray);
    final strayHash = await hashOfFile(strayFile);
    await backend().uploadFile(strayHash, strayFile);
    pb.blobs.values.firstWhere((x) => x['sha256'] == strayHash)['updated'] = '2026-01-01 00:00:00.000Z';
    time = time.add(const Duration(days: 2));
    await phoneFiles.run();
    expect(pb.blobs.values.map((x) => x['sha256']).toSet(), {sha, artHash}, reason: 'the stray one is cleared');

    phoneFiles.dispose();
    macFiles.dispose();
    await phone.close();
    await mac.close();
  });

  test('with a run-out sign-in nothing is asked of the server, and it\'s said plainly', () async {
    final meta = MemorySyncBackend();
    final phone = Device('phone', meta, now: () => DateTime.utc(2026, 11, 29));
    final store = FileStore(Directory(p.join(dir.path, 'out'))..createSync());
    final files = FileSync(
        repo: phone.repo, store: store, backend: backend(), prepare: () async => throw const SignInNeeded(), mobileDataOnly: () async => false);
    await files.run();
    expect(files.status.value.phase, FilePhase.failing);
    expect(files.status.value.error, 'Your sign-in to the server has run out. Sign in again.');
    expect(pb.blobs, isEmpty);
    await expectLater(files.spaceUsed(), throwsA(isA<SignInNeeded>()));
    files.dispose();
    await phone.close();
  });

  // The real server, when there is one (see server/README.md).
  final env = Platform.environment;
  final url = env['CASSETTE_PB_URL'];
  final real = url != null && env['CASSETTE_PB_EMAIL'] != null && env['CASSETTE_PB_PASSWORD'] != null;

  group('against a real PocketBase', skip: real ? false : 'set CASSETTE_PB_URL, CASSETTE_PB_EMAIL and CASSETTE_PB_PASSWORD', () {
    Future<PocketBaseBackend> signedIn() async {
      final c = PbClient(Uri.parse(url!));
      await c.signIn(env['CASSETTE_PB_EMAIL']!, env['CASSETTE_PB_PASSWORD']!);
      return PocketBaseBackend(c, blobs: BlobTransfer(c, parallel: 1));
    }

    test('a 20 MB file: stopped halfway, carried on, fetched, checked, listed, deleted', () async {
      final big = File('${dir.path}/big.bin');
      final data = Uint8List(20 * 1024 * 1024 + 123);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i * 131 + (i >> 9) + DateTime.now().microsecond) & 0xFF;
      }
      big.writeAsBytesSync(data);
      final hash = await hashOfFile(big);
      final b = await signedIn();
      await b.deleteFile(hash);

      var calls = 0;
      await expectLater(b.uploadFile(hash, big, cancelled: () => ++calls > 2), throwsA(isA<FileTransferCancelled>()));
      expect(await b.hasFile(hash), isFalse);
      var sent = 0;
      await b.uploadFile(hash, big, onBytes: (n) => sent += n);
      expect(sent, data.length);
      expect(await b.hasFile(hash), isTrue);
      expect((await b.listFiles()).where((f) => f.sha256 == hash).single.size, data.length);

      final part = File('${dir.path}/big.part');
      calls = 0;
      await expectLater(b.downloadFile(hash, part, cancelled: () => ++calls > 2), throwsA(isA<FileTransferCancelled>()));
      await b.downloadFile(hash, part);
      expect(await hashOfFile(part), hash);

      await b.deleteFile(hash);
      expect(await b.hasFile(hash), isFalse);
    });
  });
}
