import 'dart:convert';
import 'dart:io';

import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/change.dart';
import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/engine/hlc.dart';
import 'package:cassette/sync/engine/log_compaction.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_harness.dart';

void main() {
  late Directory folder;
  setUp(() async => folder = await Directory.systemTemp.createTemp('folder_backend'));
  tearDown(() async {
    if (await folder.exists()) await folder.delete(recursive: true);
  });

  Change change(String device, int n) =>
      Change(entity: 'group', id: 'g$n', hlc: Hlc(1700000000000 + n, 0, device), fields: {'name': 'G$n'});

  test('each device writes its own file; everyone reads them all, and only once', () async {
    final phone = FolderSyncBackend(folder, 'phone');
    final mac = FolderSyncBackend(folder, 'mac');
    await phone.push([change('phone', 1), change('phone', 2)]);
    await mac.push([change('mac', 3)]);
    expect(File('${folder.path}/devices/phone.jsonl').readAsLinesSync(), hasLength(2));

    final first = await mac.pull(null);
    expect(first.changes.map((c) => c.id).toSet(), {'g1', 'g2', 'g3'});
    expect(first.more, isFalse);
    expect((await mac.pull(first.cursor)).changes, isEmpty);

    await phone.push([change('phone', 4)]);
    final next = await mac.pull(first.cursor);
    expect(next.changes.single.id, 'g4');
    expect(next.changes.single.fields, {'name': 'G4'});
    expect(next.changes.single.hlc, Hlc(1700000000004, 0, 'phone'));
  });

  test('pages through big files', () async {
    final phone = FolderSyncBackend(folder, 'phone');
    await phone.push([for (var i = 0; i < 25; i++) change('phone', i)]);
    await FolderSyncBackend(folder, 'mac').push([for (var i = 100; i < 105; i++) change('mac', i)]);
    final ids = <String>[];
    String? cursor;
    var pages = 0;
    while (true) {
      final page = await phone.pull(cursor, limit: 10);
      pages++;
      ids.addAll(page.changes.map((c) => c.id));
      cursor = page.cursor;
      if (!page.more) break;
    }
    expect(ids, hasLength(30));
    expect(ids.toSet(), hasLength(30));
    expect(pages, 3);
  });

  test('a line still being copied in waits for the next pull', () async {
    final mac = FolderSyncBackend(folder, 'mac');
    final file = File('${folder.path}/devices/phone.jsonl');
    await file.parent.create(recursive: true);
    final line = jsonEncode(change('phone', 1).toJson());
    await file.writeAsString(line.substring(0, 20));
    final first = await mac.pull(null);
    expect(first.changes, isEmpty);
    await file.writeAsString('${line.substring(20)}\n', mode: FileMode.append);
    expect((await mac.pull(first.cursor)).changes.single.id, 'g1');
  });

  test('a damaged line is skipped, not fatal', () async {
    final file = File('${folder.path}/devices/phone.jsonl');
    await file.parent.create(recursive: true);
    await file.writeAsString('{not json\n${jsonEncode(change('phone', 2).toJson())}\n');
    expect((await FolderSyncBackend(folder, 'mac').pull(null)).changes.single.id, 'g2');
  });

  test('a folder that went away is an error, not a new empty library', () async {
    final gone = FolderSyncBackend(Directory('${folder.path}/nope'), 'mac');
    expect(gone.pull(null), throwsA(isA<SyncFolderMissing>()));
    expect(gone.push([change('mac', 1)]), throwsA(isA<SyncFolderMissing>()));
    expect(Directory('${folder.path}/nope').existsSync(), isFalse);
  });

  test('a new folder gets the whole library, each field at its own clock', () async {
    var time = DateTime.utc(2026, 11, 20, 9);
    DateTime now() => time;
    final old = await Directory.systemTemp.createTemp('old_folder');
    final phone = Device('phone', FolderSyncBackend(old, 'phone'), now: now);
    await phone.repo.saveBook(book('b'));
    time = time.add(const Duration(minutes: 1));
    await phone.repo.updateBook('b', (b) => b.copyWith(author: 'F. Herbert'));
    await phone.repo.saveBookmark(Bookmark(id: 'm', bookId: 'b', time: const Duration(minutes: 3), label: 'Here'));
    await phone.sync();
    final clocksBefore = await phone.db.select(phone.db.fieldClocks).get();

    // Later, a second device that only ever saw the new folder.
    await phone.repo.queueEverything();
    final moved = Device('phone', FolderSyncBackend(folder, 'phone'), now: now, db: phone.db);
    await moved.sync();
    final mac = Device('mac', FolderSyncBackend(folder, 'mac'), now: now);
    await mac.sync();

    expect(await mac.synced(), await phone.synced());
    expect(await phone.db.select(phone.db.fieldClocks).get(), clocksBefore, reason: 'nothing on the phone moved');
    final macClocks = {for (final c in await mac.db.select(mac.db.fieldClocks).get()) '${c.entity}/${c.entityId}/${c.field}': c.hlc};
    final phoneClocks = {for (final c in clocksBefore) '${c.entity}/${c.entityId}/${c.field}': c.hlc};
    expect(macClocks, phoneClocks, reason: 'the title keeps its older clock, the author its newer one');

    await phone.close();
    await mac.close();
    await old.delete(recursive: true);
  });

  group('a log that grew long is replaced by its compacted form', () {
    // The same group's name, edited again and again.
    Change edit(String device, int n, {String id = 'g1', Map<String, Object?>? fields}) =>
        Change(entity: 'group', id: id, hlc: Hlc(1700000000000 + n, 0, device), fields: fields ?? {'name': 'Name $n'});
    final now = DateTime.fromMillisecondsSinceEpoch(1700000100000);

    List<String> logs() => [for (final f in Directory('${folder.path}/devices').listSync()) f.uri.pathSegments.last]..sort();

    test('only what still counts stays, and it applies the same', () {
      final log = [
        edit('phone', 1),
        edit('phone', 2, fields: {'name': 'Two', 'color': 'red'}),
        edit('phone', 3, fields: {'color': 'blue'}),
        edit('phone', 4, id: 'g2'),
      ];
      final kept = compactChanges(log, now: now);
      expect(kept.map((c) => '${c.id} ${c.fields}'), ['g1 {color: blue, name: Two}', 'g1 {color: blue}', 'g2 {name: Name 4}']);
    });

    test('a record deleted long ago goes; one deleted lately, or brought back, stays', () {
      final old = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      Change at(String id, int ms, Map<String, Object?> f) => Change(entity: 'group', id: id, hlc: Hlc(ms, 0, 'phone'), fields: f);
      final kept = compactChanges([
        at('gone', old, {'name': 'x'}),
        at('gone', old + 1, {'deleted': true}),
        at('recent', old, {'name': 'y'}),
        at('recent', now.millisecondsSinceEpoch - 1000, {'deleted': true}),
        at('back', old, {'name': 'z'}),
        at('back', old + 1, {'deleted': true}),
        at('back', old + 2, {'deleted': false}),
      ], now: DateTime.utc(2026, 11, 1));
      expect(kept.map((c) => c.id).toSet(), {'recent', 'back'});
    });

    test('too short, or little to gain: left alone', () async {
      final phone = FolderSyncBackend(folder, 'phone');
      await phone.push([for (var i = 0; i < 20; i++) edit('phone', i)]);
      expect(await phone.compactOwnLog(now: now), isFalse, reason: 'under a megabyte');
      await phone.push([for (var i = 0; i < 20; i++) edit('phone', 100 + i, id: 'x$i')]);
      expect(await phone.compactOwnLog(now: now, minBytes: 0), isFalse, reason: 'half of it is still needed');
      expect(logs(), ['phone.jsonl']);
    });

    test('the next log is written, new pulls read it, and the old one goes after a day', () async {
      final phone = FolderSyncBackend(folder, 'phone');
      final mac = FolderSyncBackend(folder, 'mac');
      await phone.push([for (var i = 0; i < 50; i++) edit('phone', i)]);
      final before = await mac.pull(null);
      expect(before.changes, hasLength(50));

      expect(await phone.compactOwnLog(now: now, minBytes: 0), isTrue);
      expect(logs(), ['phone.1.jsonl', 'phone.jsonl']);
      expect(File('${folder.path}/devices/phone.1.jsonl').readAsLinesSync(), hasLength(1));

      // One that was reading the old log moves on to the new one.
      await phone.push([edit('phone', 60, id: 'g2')]);
      final after = await mac.pull(before.cursor);
      expect(after.changes.map((c) => '${c.id} ${c.fields}'), ['g1 {name: Name 49}', 'g2 {name: Name 60}']);
      expect((await mac.pull(after.cursor)).changes, isEmpty);
      expect(File('${folder.path}/devices/phone.jsonl').readAsLinesSync(), hasLength(50), reason: 'the old log is untouched');

      // One new to the folder reads only the new log.
      expect((await FolderSyncBackend(folder, 'tablet').pull(null)).changes, hasLength(2));

      // The old log stays a day, then goes.
      expect(await phone.compactOwnLog(now: DateTime.now().add(const Duration(hours: 2))), isFalse);
      expect(logs(), ['phone.1.jsonl', 'phone.jsonl']);
      await phone.compactOwnLog(now: DateTime.now().add(const Duration(days: 2)));
      expect(logs(), ['phone.1.jsonl']);
      expect((await mac.pull(after.cursor)).changes, isEmpty);
    });

    test('a half-written new log is started over, and compacting again goes on from the newest', () async {
      final phone = FolderSyncBackend(folder, 'phone');
      await phone.push([for (var i = 0; i < 50; i++) edit('phone', i)]);
      File('${folder.path}/devices/phone.1.jsonl.part').writeAsStringSync('{"entity":"gro');
      expect(await phone.compactOwnLog(now: now, minBytes: 0), isTrue);
      expect(logs(), ['phone.1.jsonl', 'phone.jsonl']);
      expect(File('${folder.path}/devices/phone.1.jsonl').readAsLinesSync(), hasLength(1));

      await phone.push([for (var i = 100; i < 150; i++) edit('phone', i)]);
      expect(await phone.compactOwnLog(now: now, minBytes: 0), isTrue);
      expect(logs(), contains('phone.2.jsonl'));
      expect((await FolderSyncBackend(folder, 'mac').pull(null)).changes.single.fields, {'name': 'Name 149'});
    });

    test('a new device ends up with the same library as one that saw the whole history', () async {
      var time = DateTime.utc(2026, 11, 20, 9);
      DateTime clock() => time;
      final phone = Device('phone', FolderSyncBackend(folder, 'phone'), now: clock);
      await phone.repo.saveBook(book('b'));
      for (var i = 0; i < 30; i++) {
        time = time.add(const Duration(minutes: 1));
        await phone.repo.updateBook('b', (b) => b.copyWith(author: 'Author $i'));
        await phone.repo.saveBookmark(Bookmark(id: 'm', bookId: 'b', time: Duration(minutes: i), label: 'Mark $i'));
      }
      await phone.sync();
      final early = Device('mac', FolderSyncBackend(folder, 'mac'), now: clock);
      await early.sync();

      // The engine tidies the log when a sync leaves nothing waiting.
      final backend = phone.backend as FolderSyncBackend;
      expect(await backend.compactOwnLog(now: time, minBytes: 0), isTrue);
      time = time.add(const Duration(minutes: 1));
      await phone.repo.updateBook('b', (b) => b.copyWith(title: 'Dune Messiah'));
      await phone.sync();
      await early.sync();

      final late = Device('tablet', FolderSyncBackend(folder, 'tablet'), now: clock);
      await late.sync();
      expect(await late.synced(), await phone.synced());
      expect(await early.synced(), await phone.synced());
      expect(await phone.db.select(phone.db.fieldClocks).get(), isNotEmpty);

      await phone.close();
      await early.close();
      await late.close();
    });
  });

  group('a provider that keeps files online until they are used (iCloud Drive)', () {
    // The fake provider: a file is a `.name.icloud` stub until it's asked for.
    final fetched = <String>[];
    Future<void> fetch(String path) async {
      final f = File(path);
      final stub = File('${f.parent.path}/.${f.uri.pathSegments.last}.icloud');
      if (await stub.exists()) {
        await stub.rename(path);
        fetched.add(f.uri.pathSegments.last);
      }
    }

    setUp(fetched.clear);

    Future<void> goOnline(String path) async {
      final f = File(path);
      await f.rename('${f.parent.path}/.${f.uri.pathSegments.last}.icloud');
    }

    test('a change log that is only online is fetched, read, and read once', () async {
      final phone = FolderSyncBackend(folder, 'phone');
      await phone.push([change('phone', 1), change('phone', 2)]);
      await goOnline('${folder.path}/devices/phone.jsonl');

      final mac = FolderSyncBackend(folder, 'mac', materialize: fetch);
      final page = await mac.pull(null);
      expect(page.changes.map((c) => c.id), ['g1', 'g2']);
      expect(fetched, ['phone.jsonl']);
      expect((await mac.pull(page.cursor)).changes, isEmpty);

      // Without the hook the stub is just a file with a strange name.
      await goOnline('${folder.path}/devices/phone.jsonl');
      expect((await FolderSyncBackend(folder, 'x').pull(null)).changes, isEmpty);
    });

    test('a file that is only online is there, is listed, and is fetched when downloaded', () async {
      final sha = 'a' * 64;
      final source = File('${folder.path}/source.bin')..writeAsBytesSync(List.generate(1000, (i) => i % 251));
      final mac = FolderSyncBackend(folder, 'mac', materialize: fetch);
      await mac.uploadFile(sha, source);
      await goOnline('${folder.path}/blobs/$sha');

      expect(await mac.hasFile(sha), isTrue);
      expect((await mac.listFiles()).map((f) => f.sha256), [sha]);
      // Sending it again doesn't start over.
      await mac.uploadFile(sha, source);
      expect(File('${folder.path}/blobs/$sha.part').existsSync(), isFalse);

      final part = File('${folder.path}/got.part');
      await mac.downloadFile(sha, part);
      expect(part.readAsBytesSync(), source.readAsBytesSync());
      expect(fetched, [sha]);

      await goOnline('${folder.path}/blobs/$sha');
      await mac.deleteFile(sha);
      expect(await mac.hasFile(sha), isFalse);
    });

    test('a file the provider can not bring is "not here yet", not a crash', () async {
      final sha = 'b' * 64;
      final mac = FolderSyncBackend(folder, 'mac', materialize: (_) async => throw const FileSystemException('offline'));
      await Directory('${folder.path}/blobs').create();
      File('${folder.path}/blobs/.$sha.icloud').writeAsStringSync('stub');
      await expectLater(mac.downloadFile(sha, File('${folder.path}/p.part')), throwsA(isA<Exception>()));
    });
  });
}
