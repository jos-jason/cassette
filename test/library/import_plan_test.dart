import 'package:cassette/library/import_plan.dart';
import 'package:cassette/media/duration.dart';
import 'package:cassette/media/metadata/audio_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

ScannedFile file(String path,
        {String? album, String? title, String? artist, String? track, String? disc, String? date, int minutes = 10, String? cover}) =>
    ScannedFile(
      path: path,
      sizeBytes: 1000,
      format: AudioFormat.mp3,
      duration: Duration(minutes: minutes),
      metadata: AudioMetadata(
        album: album,
        title: title,
        artist: artist,
        track: TrackNumber.parse(track),
        disc: TrackNumber.parse(disc),
        year: date,
      ),
      coverPath: cover,
    );

List<String> names(List<ScannedFile> files) => [for (final f in files) f.fileName];

void main() {
  group('grouping', () {
    test('separate books in one folder stay separate', () {
      final plan = planImport([
        file('/a/Dune.mp3', album: 'Dune', artist: 'Frank Herbert'),
        file('/a/Emma.mp3', album: 'Emma', artist: 'Jane Austen'),
        file('/a/Untagged.mp3'),
      ]);
      expect(plan.clusters, isEmpty);
      expect(plan.needsReview, isFalse, reason: 'no question to ask');
      expect([for (final b in plan.books) b.title], ['Dune', 'Emma', 'Untagged']);
    });

    test('a shared album tag makes a cluster, ordered by track', () {
      final plan = planImport([
        file('/b/part two.m4b', album: 'The Gold Standard', title: 'The Gold Standard, Part 2', track: '2/2', artist: 'S. Ammous'),
        file('/b/part one.m4b', album: 'The Gold Standard', title: 'The Gold Standard, Part 1', track: '1/2', artist: 'S. Ammous'),
      ]);
      final c = plan.clusters.single;
      expect((c.title, c.sameAlbum), ('The Gold Standard', true));
      expect(names(c.files), ['part one.m4b', 'part two.m4b']);

      final book = plan.books.single;
      expect(book.author, 'S. Ammous');
      expect(book.duration, const Duration(minutes: 20));
      expect(book.fileTitles, ['Part 1', 'Part 2'], reason: 'the book title is taken off each chapter name');
    });

    test('choosing "separate books" makes one book per file', () {
      final plan = planImport([
        file('/b/1.mp3', album: 'Stories', title: 'The First'),
        file('/b/2.mp3', album: 'Stories', title: 'The Second'),
      ]);
      plan.clusters.single.asOneBook = false;
      expect([for (final b in plan.books) b.title], ['Stories', 'Stories'],
          reason: 'like the Swift app: the album tag names each book');
      expect([for (final b in plan.books) b.files.length], [1, 1]);
    });

    test('untagged files with matching names cluster, ordered by recording date', () {
      final plan = planImport([
        file('/v/Tea - may 10 2024.m4a', title: 'Tea - may 10 2024', date: '2024-05-10T20:00:00Z'),
        file('/v/Tea - apr 26 2024.m4a', title: 'Tea - apr 26 2024', date: '2024-04-26T23:30:57Z'),
        file('/v/Tea may 2 2024.m4a', title: 'Tea may 2 2024', date: '2024-05-02T21:00:00Z'),
      ]);
      final c = plan.clusters.single;
      expect((c.title, c.sameAlbum), ('Tea', false));
      expect(names(c.files), ['Tea - apr 26 2024.m4a', 'Tea may 2 2024.m4a', 'Tea - may 10 2024.m4a']);
    });

    test('without tracks or dates, natural name order', () {
      final plan = planImport([
        file('/n/Book Part 10.mp3'),
        file('/n/Book Part 2.mp3'),
        file('/n/Book Part 1.mp3'),
      ]);
      expect(names(plan.clusters.single.files), ['Book Part 1.mp3', 'Book Part 2.mp3', 'Book Part 10.mp3']);
      expect(plan.clusters.single.title, 'Book');
    });

    test('untagged numbered files are one book named after the folder', () {
      final plan = planImport([file('/x/My Book/02.mp3'), file('/x/My Book/01.mp3')]);
      expect(plan.clusters.single.title, 'My Book');
      expect(names(plan.clusters.single.files), ['01.mp3', '02.mp3']);
    });

    test('disc numbers come before track numbers', () {
      final plan = planImport([
        file('/d/a.mp3', album: 'X', disc: '2', track: '1'),
        file('/d/b.mp3', album: 'X', disc: '1', track: '2'),
        file('/d/c.mp3', album: 'X', disc: '1', track: '1'),
      ]);
      expect(names(plan.clusters.single.files), ['c.mp3', 'b.mp3', 'a.mp3']);
    });

    test('clusters never span folders', () {
      final plan = planImport([
        file('/one/a.mp3', album: 'Same'),
        file('/two/b.mp3', album: 'Same'),
      ]);
      expect(plan.clusters, isEmpty);
      expect(plan.books, hasLength(2));
    });

    test('a tagged whole-book file is not pulled into a cluster of untagged recordings', () {
      final plan = planImport([
        file('/t/Tea.m4b', album: 'Tea', title: 'Tea'),
        file('/t/Tea 1.m4a'),
        file('/t/Tea 2.m4a'),
      ]);
      expect(names(plan.clusters.single.files), ['Tea 1.m4a', 'Tea 2.m4a']);
      expect(names(plan.singles), ['Tea.m4b']);
    });

    test('skipped files alone are worth a review', () {
      final plan = planImport([file('/a/x.mp3')], skipped: [const SkippedFile('/a/y.aax', SkipReason.audible)]);
      expect(plan.needsReview, isTrue);
    });
  });

  group('titles', () {
    test('album wins over title, as in the Swift app; "(Unabridged)" is dropped', () {
      final plan = planImport([file('/a/x.mp3', album: 'Algorithms to Live By (Unabridged)', title: 'Track 1')]);
      expect(plan.books.single.title, 'Algorithms to Live By');
    });

    test('file name when there are no tags', () {
      expect(planImport([file('/a/My Book.mp3')]).books.single.title, 'My Book');
    });

    test('cleanTitle', () {
      expect(cleanTitle('Dune [Unabridged]'), 'Dune');
      expect(cleanTitle('Dune - Unabridged'), 'Dune');
      expect(cleanTitle('Unabridged'), 'Unabridged', reason: 'never empty');
      expect(cleanTitle('  Emma  '), 'Emma');
    });

    test('chapter names keep the full title when they don\'t all share the book title', () {
      final plan = planImport([
        file('/c/1.mp3', album: 'Collection', title: 'Collection - One', track: '1'),
        file('/c/2.mp3', album: 'Collection', title: 'Something Else', track: '2'),
      ]);
      expect(plan.books.single.fileTitles, ['Collection - One', 'Something Else']);
    });

    test('nameStem drops numbers, dates and part words', () {
      expect(nameStem('Tea with the black dragon - apr 26 2024'), 'tea with the black dragon');
      expect(nameStem('Tea with the black dragon may 1 2024'), 'tea with the black dragon');
      expect(nameStem('Dune_Part_03'), 'dune');
      expect(nameStem('CD2 Track 07'), '');
    });

    test('naturalCompare', () {
      final xs = ['a10', 'a2', 'A1', 'b'];
      xs.sort(naturalCompare);
      expect(xs, ['A1', 'a2', 'a10', 'b']);
    });
  });

  test('cover found next to any file of a cluster', () {
    final plan = planImport([
      file('/c/1.mp3', album: 'X', track: '1'),
      file('/c/2.mp3', album: 'X', track: '2', cover: '/c/cover.jpg'),
    ]);
    expect(plan.books.single.coverPath, '/c/cover.jpg');
  });
}
