import 'package:cassette/data/database.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late CassetteDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('test-device'));
  });
  tearDown(() => db.close());

  Book sample(String id, {String title = 'Dune'}) => Book(
        id: id,
        title: title,
        author: 'Frank Herbert',
        series: 'Dune',
        bookNumber: '1',
        duration: const Duration(hours: 21),
        dateAdded: DateTime.utc(2026, 1, 1),
        lastInteracted: DateTime.utc(2026, 1, 2),
        fingerprint: 'v1:abc',
      );

  test('saves and reads back a book', () async {
    await repo.saveBook(sample('b1'));
    final book = await repo.getBook('b1');
    expect(book?.title, 'Dune');
    expect(book?.duration, const Duration(hours: 21));
    expect((await repo.findByFingerprint('v1:abc'))?.id, 'b1');
  });

  test('every write is stamped with a newer clock and logged', () async {
    await repo.saveBook(sample('b1'));
    await repo.saveBook(sample('b1', title: 'Dune (unabridged)'));
    final row = await (db.select(db.books)..where((b) => b.id.equals('b1'))).getSingle();
    expect(row.updatedBy, 'test-device');

    final log = await (db.select(db.changeLog)..orderBy([(c) => OrderingTerm.asc(c.seq)])).get();
    expect(log, hasLength(2));
    expect(log[1].hlc.compareTo(log[0].hlc), greaterThan(0));
    expect(row.updatedAt, log[1].hlc);
  });

  test('deleting a book tombstones it and its bookmarks', () async {
    await repo.saveBook(sample('b1'));
    await repo.saveBookmark(const Bookmark(id: 'm1', bookId: 'b1', time: Duration(minutes: 5), label: 'Litany'));
    await repo.deleteBook('b1');

    expect(await repo.getBook('b1'), isNull);
    expect(await repo.watchBooks().first, isEmpty);
    expect(await repo.watchBookmarks('b1').first, isEmpty);
    final rows = await db.select(db.bookmarks).get();
    expect(rows.single.deleted, isTrue, reason: 'kept as a tombstone so the delete can sync');
  });

  test('bookmarks are ordered by time and keep color and note', () async {
    await repo.saveBook(sample('b1'));
    await repo.saveBookmark(const Bookmark(id: 'late', bookId: 'b1', time: Duration(hours: 2), label: 'Late'));
    await repo.saveBookmark(const Bookmark(
        id: 'early', bookId: 'b1', time: Duration(minutes: 1), label: 'Early',
        color: BookmarkColor.pink, note: 'Fear is the mind-killer'));
    final marks = await repo.watchBookmarks('b1').first;
    expect(marks.map((m) => m.id), ['early', 'late']);
    expect(marks.first.color, BookmarkColor.pink);
    expect(marks.first.note, 'Fear is the mind-killer');
  });

  test('progress is stored per book and replaced on save', () async {
    await repo.saveBook(sample('b1'));
    await repo.saveProgress(Progress(bookId: 'b1', position: const Duration(minutes: 10), listenedAt: DateTime.utc(2026, 2, 1)));
    await repo.saveProgress(Progress(bookId: 'b1', position: const Duration(minutes: 3), listenedAt: DateTime.utc(2026, 2, 2)));
    final p = await repo.watchProgress('b1').first;
    expect(p?.position, const Duration(minutes: 3), reason: 'latest listen wins, even if earlier in the book');
  });

  test('group stream updates when membership changes', () async {
    await repo.saveBook(sample('b1'));
    await repo.saveBook(sample('b2', title: 'Dune Messiah'));
    await repo.saveGroup('g1', 'Favorites');

    final updates = repo.watchGroups().map((gs) => gs.single.bookIds);
    final expectation = expectLater(updates, emitsInOrder([
      <String>[],
      ['b1'],
      ['b1', 'b2'],
      ['b2'],
    ]));
    await pumpEventQueue();
    await repo.addToGroup('g1', 'b1', sortKey: 1);
    await pumpEventQueue();
    await repo.addToGroup('g1', 'b2', sortKey: 2);
    await pumpEventQueue();
    await repo.removeFromGroup('g1', 'b1');
    await expectation;
  });
}
