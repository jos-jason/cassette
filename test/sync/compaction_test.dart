import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_harness.dart';

/// Deletions are kept 90 days, then cleared (plan §3).
void main() {
  late MemorySyncBackend backend;
  late Device phone, mac;
  var time = DateTime.utc(2026, 1, 1, 9);
  Duration days(int n) => Duration(days: n);

  setUp(() {
    backend = MemorySyncBackend();
    time = DateTime.utc(2026, 1, 1, 9);
    phone = Device('phone', backend, now: () => time);
    mac = Device('mac', backend, now: () => time);
  });

  tearDown(() async {
    await phone.close();
    await mac.close();
  });

  Future<int> count(Device d, String table) async =>
      (await d.db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle()).data['n'] as int;

  Future<int> clocks(Device d) => count(d, 'field_clocks');

  Future<void> syncBoth() async {
    await phone.sync();
    await mac.sync();
    await phone.sync();
  }

  Future<void> fill() async {
    await phone.repo.saveBook(book('gone'));
    await phone.repo.saveBook(book('kept', title: 'Emma'));
    await phone.repo.saveBookmark(Bookmark(id: 'm', bookId: 'gone', time: const Duration(minutes: 3), label: 'x'));
    await phone.repo.saveProgress(Progress(bookId: 'gone', position: const Duration(minutes: 9), listenedAt: time));
    await phone.repo.saveArt(const BookArt(bookId: 'gone', kind: ArtKind.embedded, sha256: 'ab'));
    await phone.repo.saveBookFiles('gone', const [BookFile(id: 'f', bookId: 'gone', ordinal: 0, fileName: 'a.mp3', sizeBytes: 5)]);
    await phone.repo.saveGroup('g', 'Sci-fi');
    await phone.repo.addToGroup('g', 'gone');
    await phone.repo.addToGroup('g', 'kept');
  }

  test('a deletion is kept for 90 days, then it and everything under it goes', () async {
    await fill();
    await syncBoth();
    await phone.repo.deleteBook('gone');
    await phone.repo.deleteGroup('g');
    await syncBoth();
    final before = await clocks(phone);

    time = time.add(days(89));
    await syncBoth();
    expect(await count(phone, 'books'), 2);
    expect(await clocks(phone), before);

    time = time.add(days(2));
    final report = await phone.sync();
    expect(report.cleared, greaterThan(0));
    await mac.sync();
    for (final d in [phone, mac]) {
      expect(await count(d, 'books'), 1, reason: d.name);
      expect(await count(d, 'bookmarks'), 0);
      expect(await count(d, 'progress_entries'), 0);
      expect(await count(d, 'art'), 0);
      expect(await count(d, 'book_files'), 0);
      expect(await count(d, 'groups'), 0);
      expect(await count(d, 'group_books'), 0);
      expect(await clocks(d), lessThan(before));
    }
    expect(await phone.synced(), await mac.synced());
    expect((await phone.repo.getBook('kept'))!.title, 'Emma');
  });

  test('a record brought back after its deletion isn\'t cleared, and one deleted last week stays', () async {
    await fill();
    await syncBoth();
    await phone.repo.deleteBook('gone');
    await syncBoth();
    time = time.add(days(50));
    await mac.sync();
    await mac.repo.saveBook(book('gone', title: 'Back'));
    time = time.add(days(50));
    await mac.repo.saveBook(book('recent', title: 'New'));
    await mac.repo.deleteBook('recent');
    await syncBoth();
    expect((await phone.repo.getBook('gone'))!.title, 'Back');
    expect(await phone.repo.getBook('recent'), isNull);
    expect(await count(phone, 'books'), 3, reason: 'kept, the one brought back, and last-moment delete');
    expect(await phone.synced(), await mac.synced());
  });

  test('a device that joins later gets the whole history and ends the same', () async {
    await fill();
    await syncBoth();
    await phone.repo.deleteBook('gone');
    await syncBoth();
    time = time.add(days(120));
    await syncBoth();

    final tablet = Device('tablet', backend, now: () => time);
    await tablet.sync();
    await phone.sync();
    expect(await tablet.synced(), await phone.synced());
    expect(await count(tablet, 'books'), 1, reason: 'the old deletion is cleared on arrival');
    await tablet.close();
  });

  test('a device away for longer sends what\'s left again, so nothing is left half-restored', () async {
    await fill();
    await syncBoth();
    await phone.repo.deleteBook('gone');
    await phone.sync();
    time = time.add(days(1));
    await mac.repo.updateBook('gone', (b) => b.copyWith(author: 'Someone'));
    time = time.add(days(95));
    await phone.sync();
    expect(await phone.repo.getBook('gone'), isNull);

    // What the app does when it's been away more than 90 days: take in
    // what happened, then send what's left again.
    await mac.sync();
    await mac.repo.queueEverything();
    await syncBoth();
    expect(await mac.synced(), await phone.synced());
    expect(await count(phone, 'bookmarks'), 0, reason: 'what was deleted stays deleted');
    expect((await phone.repo.getBook('gone'))!.author, 'Someone');
    expect((await phone.repo.getBook('gone'))!.title, 'Dune', reason: 'the whole book, not only the edited field');
  });
}
