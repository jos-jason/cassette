import 'dart:io';
import 'dart:math';

import 'package:cassette/data/database.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/pocketbase/pocketbase_backend.dart';
import 'package:cassette/sync/engine/records.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pocketbase_backend_test.dart' show FakeChanges;
import 'sync_harness.dart';

/// Property tests (plan §3): devices making random changes, syncing at
/// random moments, with clocks that disagree, all end up the same; and
/// the same changes applied in any order give the same library.
void main() {
  const seeds = 40;
  const steps = 80;

  /// With [folder], the devices sync through it (each its own backend);
  /// otherwise through one shared [MemorySyncBackend].
  Future<(List<Device>, MemorySyncBackend)> run(int seed, {Directory? folder, int steps = steps, SyncBackend Function(String name)? backendFor}) async {
    final rnd = Random(seed);
    final backend = MemorySyncBackend();
    SyncBackend via(String name) => backendFor != null ? backendFor(name) : folder == null ? backend : FolderSyncBackend(folder, name);
    var time = DateTime.utc(2026, 11, 19, 9);
    DateTime now() => time;
    final devices = [
      Device('phone', via('phone'), now: now),
      Device('laptop', via('laptop'), now: now, skew: const Duration(minutes: 4)),
      Device('ipad', via('ipad'), now: now, skew: const Duration(minutes: -3)),
    ];
    var next = 0;
    String newId(String kind) => '$kind${next++}';
    T pick<T>(List<T> xs) => xs[rnd.nextInt(xs.length)];

    for (var step = 0; step < steps; step++) {
      // Sometimes many changes in the same millisecond.
      if (rnd.nextInt(4) > 0) time = time.add(Duration(milliseconds: rnd.nextInt(3000)));
      final d = pick(devices);
      final r = d.repo;
      final books = await r.watchBooks().first;
      final groups = await r.watchGroups().first;
      switch (rnd.nextInt(16)) {
        case 0 || 1:
          await r.saveBook(book(newId('b'), title: 'T${rnd.nextInt(5)}'));
        case 2 || 3 when books.isNotEmpty:
          final b = pick(books);
          await r.updateBook(b.id, (b) => switch (rnd.nextInt(4)) {
                0 => b.copyWith(title: 'T${rnd.nextInt(9)}'),
                1 => b.copyWith(author: 'A${rnd.nextInt(9)}'),
                2 => b.copyWith(customColorHex: () => rnd.nextBool() ? null : '#00${rnd.nextInt(9)}'),
                _ => b.copyWith(lastInteracted: time),
              });
        case 4 when books.isNotEmpty:
          await r.deleteBook(pick(books).id);
        case 5 || 6 when books.isNotEmpty:
          final b = pick(books);
          await r.saveBookmark(Bookmark(id: newId('m'), bookId: b.id, time: Duration(seconds: rnd.nextInt(999)), label: 'L${rnd.nextInt(5)}'));
        case 7 when books.isNotEmpty:
          final b = pick(books);
          final marks = await r.watchBookmarks(b.id).first;
          if (marks.isEmpty) break;
          final m = pick(marks);
          if (rnd.nextBool()) {
            await r.deleteBookmark(m.id);
          } else {
            await r.saveBookmark(Bookmark(id: m.id, bookId: m.bookId, time: m.time, label: m.label, note: 'N${rnd.nextInt(5)}', color: pick(BookmarkColor.values)));
          }
        case 8 when books.isNotEmpty:
          await r.saveProgress(Progress(bookId: pick(books).id, position: Duration(seconds: rnd.nextInt(9999)), listenedAt: d.clock.last.millis > 0 ? time.add(d.skew) : time));
        case 9:
          if (groups.isEmpty || rnd.nextBool()) {
            await r.saveGroup(newId('g'), 'G${rnd.nextInt(5)}');
          } else {
            final g = pick(groups);
            if (rnd.nextInt(3) == 0) {
              await r.deleteGroup(g.id);
            } else {
              await r.saveGroup(g.id, 'G${rnd.nextInt(9)}');
            }
          }
        case 10 when books.isNotEmpty && groups.isNotEmpty:
          final g = pick(groups);
          final b = pick(books);
          if (g.bookIds.contains(b.id)) {
            await r.removeFromGroup(g.id, b.id);
          } else {
            await r.appendToGroup(g.id, b.id);
          }
        case 11 when books.isNotEmpty:
          final b = pick(books);
          final kind = pick(ArtKind.values);
          if (rnd.nextBool()) {
            await r.saveArt(BookArt(bookId: b.id, kind: kind, sha256: 'h${rnd.nextInt(9)}'));
          } else {
            await r.deleteArt(b.id, kind);
          }
        case 12 when books.isNotEmpty:
          final b = pick(books);
          await r.saveBookFiles(b.id, [
            for (var i = 0; i < 1 + rnd.nextInt(2); i++)
              BookFile(id: rnd.nextBool() ? '${b.id}-f$i' : newId('f'), bookId: b.id, ordinal: i, fileName: 'p$i.m4a', sizeBytes: rnd.nextInt(99)),
          ]);
        default:
          await d.sync();
      }
    }
    // Everyone catches up: one round sends everything, the next fetches it.
    for (var round = 0; round < 2; round++) {
      for (final d in devices) {
        await d.sync();
      }
    }
    return (devices, backend);
  }

  test('devices that changed things in any order end up with the same library ($seeds runs)', () async {
    var changes = 0;
    for (var seed = 0; seed < seeds; seed++) {
      final (devices, backend) = await run(seed);
      final first = await devices.first.synced();
      for (final d in devices.skip(1)) {
        expect(await d.synced(), first, reason: 'seed $seed: ${d.name} differs from ${devices.first.name}');
      }
      changes += backend.changes.length;
      for (final d in devices) {
        await d.close();
      }
    }
    expect(changes, greaterThan(seeds * 20), reason: 'the runs did something');
  });

  test('devices syncing through a folder end up with the same library', () async {
    var books = 0;
    for (var seed = 0; seed < 10; seed++) {
      final folder = await Directory.systemTemp.createTemp('sync_folder');
      final (devices, _) = await run(500 + seed, folder: folder, steps: 60);
      final first = await devices.first.synced();
      books += first['book']!.length;
      for (final d in devices.skip(1)) {
        expect(await d.synced(), first, reason: 'seed $seed: ${d.name} differs');
      }
      expect(folder.listSync(recursive: true).whereType<File>().map((f) => f.uri.pathSegments.last).toSet(),
          containsAll(['phone.jsonl', 'laptop.jsonl', 'ipad.jsonl']));
      for (final d in devices) {
        await d.close();
      }
      await folder.delete(recursive: true);
    }
    expect(books, greaterThan(10), reason: 'the runs did something');
  });

  test('devices syncing through a PocketBase server end up with the same library', () async {
    var books = 0;
    for (var seed = 0; seed < 10; seed++) {
      final server = FakeChanges();
      final (devices, _) = await run(700 + seed,
          steps: 60, backendFor: (name) => PocketBaseBackend(server.client('u1'), batchSize: 7, retryDelay: Duration.zero));
      final first = await devices.first.synced();
      books += first['book']!.length;
      for (final d in devices.skip(1)) {
        expect(await d.synced(), first, reason: 'seed $seed: ${d.name} differs');
      }
      for (final d in devices) {
        await d.close();
      }
    }
    expect(books, greaterThan(10), reason: 'the runs did something');
  });

  test('the same changes applied in any order give the same library', () async {
    for (var seed = 0; seed < 15; seed++) {
      final (devices, backend) = await run(1000 + seed);
      final expected = await devices.first.synced();
      for (final d in devices) {
        await d.close();
      }
      for (var order = 0; order < 3; order++) {
        final shuffled = [...backend.changes]..shuffle(Random(seed * 10 + order));
        final db = CassetteDatabase(NativeDatabase.memory());
        final records = SyncRecords(db);
        await db.transaction(() async {
          for (final c in shuffled) {
            await records.apply(c);
          }
        });
        expect(await dumpSynced(db), expected, reason: 'seed $seed, order $order');
        await db.close();
      }
    }
  });
}
