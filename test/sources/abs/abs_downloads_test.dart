import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sources/abs/abs_client.dart';
import 'package:cassette/sources/abs/abs_downloads.dart';
import 'package:cassette/sources/abs/abs_playback.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'abs_test.dart' show FakeAbs;

void main() {
  late Directory tmp;
  late FakeAbs fake;
  late AbsClient client;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;
  late AbsDownloads downloads;
  late Book book;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('abs_downloads');
    fake = FakeAbs();
    await fake.start();
    final (server, tokens) = await AbsClient.signIn(fake.url, 'reader', 'secret');
    // The fixture's account can't download; this one can.
    client = AbsClient(server.copyWith(canDownload: true), tokens);
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('t'));
    store = FileStore(Directory(p.join(tmp.path, 'app')));
    downloads = AbsDownloads(repo: repo, store: store, client: (_) async => client);
    book = Book(
      id: 'b',
      title: 'Two Tides',
      dateAdded: DateTime.utc(2026),
      lastInteracted: DateTime.utc(2026),
      audioStatus: AudioStatus.remoteOnly,
      serverId: server.id,
      serverItemId: 'e96c0766',
    );
    await repo.saveBook(book);
  });
  tearDown(() async {
    client.close();
    await fake.stop();
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<List<List<int>>> stored() async => [for (final f in await repo.getBookFiles('b')) await store.audioFile(f)!.readAsBytes()];

  test('downloads every file into the library folder, and the book then plays from them', () async {
    final seen = <double?>[];
    downloads.progress.addListener(() => seen.add(downloads.progress.value['b']?.fraction));
    await downloads.download(book);
    expect(downloads.progress.value, isEmpty);
    final files = await repo.getBookFiles('b');
    expect(files.map((f) => f.fileName), ['Part 01.m4a', 'Part 02.m4a', 'Part 03.m4a']);
    expect(files.map((f) => f.title), ['Part 01', 'Part 02', 'Part 03']);
    expect(files.every((f) => f.storageMode == StorageMode.managed && f.duration > Duration.zero), isTrue);
    expect(await stored(), [FakeAbs.fileBytes('168291313', 20553), FakeAbs.fileBytes('168291320', 20686), FakeAbs.fileBytes('168291323', 20299)]);
    expect((await repo.getBook('b'))!.audioStatus, AudioStatus.local);
    expect(seen.whereType<double>().last, 1.0);
    expect((await AbsDownloads.usedSpace(repo))[book.serverId], 20553 + 20686 + 20299);
  });

  test('a dropped connection keeps what came, and trying again carries on from there', () async {
    fake.dropAfter = 5000;
    await downloads.download(book);
    expect(downloads.progress.value['b']!.failed, isTrue);
    expect((await repo.getBook('b'))!.audioStatus, AudioStatus.remoteOnly);
    expect(await repo.getBookFiles('b'), isEmpty);

    await downloads.download(book);
    expect(downloads.progress.value, isEmpty);
    expect(fake.ranges, contains('bytes=5000-'));
    expect((await stored()).first, FakeAbs.fileBytes('168291313', 20553));
  });

  test('a server that won\'t let the account download says so', () async {
    fake.forbidDownloads = true;
    await downloads.download(book);
    expect(downloads.progress.value, isEmpty, reason: 'nothing to carry on');
    final error = downloads.lastError['b'];
    expect(error, isA<AbsException>().having((e) => e.message, 'message', contains('download')));
  });

  test('removing a download deletes the files; the book streams again', () async {
    await downloads.download(book);
    await downloads.remove((await repo.getBook('b'))!);
    expect(await repo.getBookFiles('b'), isEmpty);
    expect(Directory(p.join(store.libraryDir.path, 'b')).existsSync(), isFalse);
    expect((await repo.getBook('b'))!.audioStatus, AudioStatus.remoteOnly);
  });

  test('a place made offline waits, then goes to the server unless it has a newer one', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final playback = AbsServerPlayback(client: (_) async => client, deviceId: 'd', prefs: prefs);
    final itemBook = Book(
      id: 'b',
      title: 'X',
      dateAdded: DateTime.utc(2026),
      lastInteracted: DateTime.utc(2026),
      serverId: book.serverId,
      serverItemId: 'item-1',
    );

    // Online: straight to the server.
    await playback.savePlace(itemBook, const Duration(seconds: 30), at: DateTime.now());
    expect(fake.places['item-1']!.$1, 30);
    expect(playback.waiting, isEmpty);

    // Offline: kept (across restarts, in the settings).
    await fake.stop();
    await playback.savePlace(itemBook, const Duration(seconds: 90), at: DateTime.now());
    expect(prefs.getString('abs_waiting_places'), contains('90000'));
    await playback.sendWaitingPlaces();
    expect(playback.waiting, hasLength(1), reason: 'still unreachable');

    // Back: sent.
    final again = FakeAbs();
    await again.start();
    final (server, tokens) = await AbsClient.signIn(again.url, 'reader', 'secret', id: book.serverId);
    client = AbsClient(server, tokens);
    await playback.sendWaitingPlaces();
    expect(again.places['item-1']!.$1, 90);
    expect(playback.waiting, isEmpty);

    // Listening elsewhere after the offline place: that one stays.
    await fake.stop().catchError((Object _) {});
    final offlineAt = DateTime.now().subtract(const Duration(minutes: 10));
    await again.stop();
    await playback.savePlace(itemBook, const Duration(seconds: 120), at: offlineAt);
    final third = FakeAbs();
    await third.start();
    final (s3, t3) = await AbsClient.signIn(third.url, 'reader', 'secret', id: book.serverId);
    client = AbsClient(s3, t3);
    third.places['item-1'] = (500, DateTime.now().millisecondsSinceEpoch);
    await playback.sendWaitingPlaces();
    expect(third.places['item-1']!.$1, 500);
    expect(playback.waiting, isEmpty);
    await third.stop();
    fake = FakeAbs();
    await fake.start(); // for tearDown
  });
}
