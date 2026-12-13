import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sources/abs/abs_client.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/sync/engine/hlc.dart';
import 'package:cassette/sync/engine/log_compaction.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'sync_harness.dart';

class _TidyBackend extends MemorySyncBackend implements CompactsLog {
  var tidied = 0;

  @override
  Future<bool> compactOwnLog({DateTime? now}) async {
    tidied++;
    return false;
  }
}

void main() {
  late MemorySyncBackend backend;
  late DateTime time;
  late Device phone, laptop;

  DateTime now() => time;
  void later([Duration d = const Duration(seconds: 1)]) => time = time.add(d);

  setUp(() {
    backend = MemorySyncBackend();
    time = DateTime.utc(2026, 11, 19, 9);
    phone = Device('phone', backend, now: now);
    laptop = Device('laptop', backend, now: now);
  });
  tearDown(() async {
    await phone.close();
    await laptop.close();
  });

  Future<void> both() async {
    await phone.sync();
    await laptop.sync();
    await phone.sync();
  }

  test('a book added on one device arrives on the other, without its audio', () async {
    await phone.repo.saveBook(book('b1'));
    await phone.repo.saveBookFiles('b1', [
      const BookFile(id: 'f1', bookId: 'b1', ordinal: 0, fileName: 'Dune.m4b', sizeBytes: 1000, localPath: 'b1/Dune.m4b', storageMode: StorageMode.linked, bookmark: 'secret'),
    ]);
    await both();
    final there = await laptop.repo.getBook('b1');
    expect(there?.title, 'Dune');
    expect(there?.audioStatus, AudioStatus.remoteOnly, reason: 'the audio is on the phone');
    final file = (await laptop.repo.getBookFiles('b1')).single;
    expect((file.fileName, file.sizeBytes), ('Dune.m4b', 1000));
    expect((file.localPath, file.storageMode, file.bookmark), (null, StorageMode.managed, null), reason: 'where a file is stays on its device');
    expect(await laptop.synced(), await phone.synced());
  });

  test('different fields changed on two devices both stay', () async {
    await phone.repo.saveBook(book('b1'));
    await both();
    later();
    await phone.repo.updateBook('b1', (b) => b.copyWith(title: 'Dune (Phone)'));
    later();
    await laptop.repo.updateBook('b1', (b) => b.copyWith(author: 'F. Herbert'));
    await both();
    for (final d in [phone, laptop]) {
      final b = (await d.repo.getBook('b1'))!;
      expect((b.title, b.author), ('Dune (Phone)', 'F. Herbert'), reason: d.name);
    }
  });

  test('the same field changed on two devices: the later change wins, whichever syncs first', () async {
    await phone.repo.saveBook(book('b1'));
    await both();
    later();
    await phone.repo.updateBook('b1', (b) => b.copyWith(title: 'Earlier'));
    later();
    await laptop.repo.updateBook('b1', (b) => b.copyWith(title: 'Later'));
    await laptop.sync(); // the later one reaches the server first
    await phone.sync();
    await laptop.sync();
    for (final d in [phone, laptop]) {
      expect((await d.repo.getBook('b1'))!.title, 'Later', reason: d.name);
    }
  });

  test('a clock running behind still sorts after what it has seen', () async {
    final slow = Device('slow', backend, now: now, skew: const Duration(minutes: -30));
    addTearDown(slow.close);
    await phone.repo.saveBook(book('b1'));
    await phone.sync();
    await slow.sync();
    later();
    await slow.repo.updateBook('b1', (b) => b.copyWith(title: 'Edited on the slow one'));
    await slow.sync();
    await phone.sync();
    expect((await phone.repo.getBook('b1'))!.title, 'Edited on the slow one');
  });

  test('a deletion beats older edits; an edit after it brings the book back', () async {
    await phone.repo.saveBook(book('b1'));
    await phone.repo.saveBookmark(const Bookmark(id: 'm1', bookId: 'b1', time: Duration(minutes: 1), label: 'Start'));
    await both();

    later();
    await laptop.repo.updateBook('b1', (b) => b.copyWith(author: 'Old edit'));
    later();
    await phone.repo.deleteBook('b1');
    await both();
    for (final d in [phone, laptop]) {
      expect(await d.repo.getBook('b1'), isNull, reason: d.name);
      expect(await d.repo.watchBookmarks('b1').first, isEmpty, reason: '${d.name}: its bookmarks went with it');
    }

    later();
    await laptop.repo.saveBook(book('b1', title: 'Back again'));
    await both();
    expect((await phone.repo.getBook('b1'))?.title, 'Back again');
  });

  test('bookmarks and collection members added on two devices at once all stay', () async {
    await phone.repo.saveBook(book('b1'));
    await phone.repo.saveBook(book('b2', title: 'Dune Messiah'));
    await phone.repo.saveGroup('g', 'Sci-fi');
    await both();

    await phone.repo.saveBookmark(const Bookmark(id: 'm-phone', bookId: 'b1', time: Duration(minutes: 3), label: 'Phone'));
    await phone.repo.appendToGroup('g', 'b1');
    await laptop.repo.saveBookmark(const Bookmark(id: 'm-laptop', bookId: 'b1', time: Duration(minutes: 9), label: 'Laptop'));
    await laptop.repo.appendToGroup('g', 'b2');
    await both();

    for (final d in [phone, laptop]) {
      expect((await d.repo.watchBookmarks('b1').first).map((m) => m.label), ['Phone', 'Laptop'], reason: d.name);
      expect((await d.repo.watchGroups().first).single.bookIds.toSet(), {'b1', 'b2'}, reason: d.name);
    }
  });

  test('the most recent listen wins, even when it went back', () async {
    await phone.repo.saveBook(book('b1'));
    await both();
    later();
    await phone.repo.saveProgress(Progress(bookId: 'b1', position: const Duration(hours: 2), listenedAt: time));
    await phone.sync();
    await laptop.sync();
    later(const Duration(minutes: 5));
    await laptop.repo.saveProgress(Progress(bookId: 'b1', position: const Duration(hours: 1), listenedAt: time));
    await both();
    expect((await phone.repo.getProgress('b1'))!.position, const Duration(hours: 1));
  });

  test('a progress saved again before sending replaces the unsent one', () async {
    await phone.repo.saveBook(book('b1'));
    for (var i = 1; i <= 5; i++) {
      later();
      await phone.repo.saveProgress(Progress(bookId: 'b1', position: Duration(minutes: i), listenedAt: time));
    }
    await phone.sync();
    expect(backend.changes.where((c) => c.entity == 'progress'), hasLength(1));
    await laptop.sync();
    expect((await laptop.repo.getProgress('b1'))!.position, const Duration(minutes: 5));
  });

  test('a server book\'s position, bookmarks and download stay with the server; its colors sync', () async {
    final server = book('abs:s:item', serverId: 's', serverItemId: 'item').copyWith(audioStatus: AudioStatus.local, serverDetails: () => '{"title":"Dune"}');
    await phone.repo.saveBook(server);
    await phone.repo.saveProgress(Progress(bookId: server.id, position: const Duration(minutes: 7), listenedAt: time));
    await phone.repo.saveBookmark(Bookmark(id: 'm', bookId: server.id, time: const Duration(minutes: 7), label: 'Here'));
    await phone.repo.saveBookFiles(server.id, [BookFile(id: 'f', bookId: server.id, ordinal: 0, fileName: 'a.m4a', sizeBytes: 1)]);
    later();
    await phone.repo.updateBook(server.id, (b) => b.copyWith(customColorHex: () => '#FF0000'));
    await both();

    expect(backend.changes.map((c) => c.entity).toSet(), {'book'});
    final there = (await laptop.repo.getBook(server.id))!;
    expect((there.customColorHex, there.serverId, there.serverItemId), ('#FF0000', 's', 'item'));
    expect((there.audioStatus, there.serverDetails), (AudioStatus.remoteOnly, null), reason: 'downloads and server details stay on the phone');
    expect(await laptop.repo.getProgress(server.id), isNull);
    expect(backend.changes.any((c) => c.fields.containsKey('serverDetails') || c.fields.containsKey('audioStatus')), isFalse);
  });

  test('an Audiobookshelf account has the same ID on every device, whatever the address', () {
    const user = '4f1c2a8e-6b0d-4c55-9a43-1d2e3f405162';
    final home = stableServerId(Uri.parse('http://192.168.1.20:13378'), user);
    final away = stableServerId(Uri.parse('https://books.example.com'), user);
    expect(home, away);
    expect(home, isNot(contains(':')), reason: 'it goes into book IDs');
    expect(stableServerId(Uri.parse('https://books.example.com'), '0a1b2c3d-0000-4000-8000-000000000000'), isNot(home));
    // Old servers' short IDs aren't unique, so the address counts.
    expect(stableServerId(Uri.parse('http://a.local'), 'root'), isNot(stableServerId(Uri.parse('http://b.local'), 'root')));
  });

  test('nothing is sent when only device-only fields changed', () async {
    await phone.repo.saveBook(book('b1'));
    await phone.sync();
    final before = backend.changes.length;
    await phone.repo.updateBook('b1', (b) => b.copyWith(audioStatus: AudioStatus.remoteOnly));
    await phone.repo.updateFileLocation('nothing', '/x');
    await phone.sync();
    expect(backend.changes, hasLength(before));
  });

  test('offline: changes wait in the log and go when the backend is back', () async {
    await phone.repo.saveBook(book('b1'));
    backend.failWith = const SocketException('offline');
    await expectLater(phone.sync(), throwsA(isA<SocketException>()));
    expect(await phone.db.select(phone.db.changeLog).get(), isNotEmpty);
    backend.failWith = null;
    await phone.sync();
    expect(await phone.db.select(phone.db.changeLog).get(), isEmpty);
    await laptop.sync();
    expect(await laptop.repo.getBook('b1'), isNotNull);
  });

  test('the clock carries on from what\'s stored after a restart, even if the time went back', () async {
    final dir = await Directory.systemTemp.createTemp('clock');
    addTearDown(() => dir.delete(recursive: true));
    final file = File(p.join(dir.path, 'db.sqlite'));
    var db = CassetteDatabase(NativeDatabase(file));
    await LibraryRepository(db, SyncClock('d', now: () => DateTime.utc(2026, 11, 19, 12))).saveBook(book('b1'));
    final stored = Hlc.parse((await db.select(db.books).getSingle()).updatedAt);
    await db.close();

    db = CassetteDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final clock = SyncClock('d', now: () => DateTime.utc(2026, 11, 19, 11)); // an hour back
    await LibraryRepository(db, clock).saveBook(book('b1', title: 'After the restart'));
    final next = Hlc.parse((await db.select(db.books).getSingle()).updatedAt);
    expect(next > stored, isTrue);
  });

  test('a library from before field clocks upgrades, and syncs whole', () async {
    final dir = await Directory.systemTemp.createTemp('upgrade');
    addTearDown(() => dir.delete(recursive: true));
    final file = File(p.join(dir.path, 'db.sqlite'));
    var db = CassetteDatabase(NativeDatabase(file));
    final old = Device('old', backend, now: now, db: db);
    await old.repo.saveBook(book('b1'));
    await old.repo.saveBookmark(const Bookmark(id: 'm1', bookId: 'b1', time: Duration(minutes: 1), label: 'Start'));
    await old.repo.saveGroup('g', 'Favorites');
    await old.repo.appendToGroup('g', 'b1');
    await old.repo.saveBook(book('gone'));
    await old.repo.deleteBook('gone');
    // Make it a schema 5 database, with an old-style log entry.
    await db.customStatement('DROP TABLE field_clocks');
    await db.customStatement('DROP TABLE sync_state');
    await db.delete(db.changeLog).go();
    await db.into(db.changeLog).insert(ChangeLogCompanion.insert(
        entity: 'book', entityId: 'b1', payload: '{"title":"Dune","dateAdded":"2026-01-01T00:00:00.000Z"}', hlc: '000000000000001-00000-old'));
    await db.customStatement('PRAGMA user_version = 5');
    await db.close();

    db = CassetteDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final upgraded = Device('old', backend, now: now, db: db);
    expect((await upgraded.repo.getBook('b1'))?.title, 'Dune');
    final log = await db.select(db.changeLog).get();
    expect(log.any((r) => r.payload.contains('2026-01-01T')), isFalse, reason: 'the old entry is replaced');
    await upgraded.sync();
    await laptop.sync();
    expect(await laptop.synced(), await upgraded.synced());
    expect(await laptop.repo.getBook('gone'), isNull);
    expect((await laptop.repo.watchGroups().first).single.bookIds, ['b1']);
  });

  test('the log is tidied after a sync that left nothing waiting, and a failing tidy does not fail the sync', () async {
    final tidy = _TidyBackend();
    final device = Device('tablet', tidy, now: now);
    await device.repo.saveBook(book('b'));
    await device.sync();
    expect(tidy.tidied, 1);
    await device.close();
  });
}
