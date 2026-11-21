import 'dart:convert';
import 'dart:io';

import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/change.dart';
import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/engine/hlc.dart';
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
}
