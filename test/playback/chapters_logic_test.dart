import 'package:cassette/domain/models.dart';
import 'package:cassette/playback/book_chapters.dart';
import 'package:cassette/playback/book_timeline.dart';
import 'package:cassette/ui/player/time_format.dart';
import 'package:flutter_test/flutter_test.dart';

Duration sec(int n) => Duration(seconds: n);
Chapter ch(String t, int s) => Chapter(title: t, start: sec(s));

void main() {
  group('bookChapters', () {
    test('one file: its own chapters, in order', () {
      final c = bookChapters(
        timeline: BookTimeline([sec(100)]),
        fileTitles: ['x'],
        embedded: [
          [ch('B', 50), ch('A', 0)],
        ],
      );
      expect([for (final x in c) x.title], ['A', 'B']);
    });

    test('several files: one chapter each, named by title, "Part n" when untitled', () {
      final c = bookChapters(
        timeline: BookTimeline([sec(10), sec(20), sec(30)]),
        fileTitles: ['Chapter 03', '', 'Chapter 05'],
        embedded: [const [], const [], const []],
      );
      expect([for (final x in c) (x.title, x.start)], [('Chapter 03', sec(0)), ('Part 2', sec(10)), ('Chapter 05', sec(30))]);
    });

    test('a file with chapters of its own keeps them, shifted into the book', () {
      final c = bookChapters(
        timeline: BookTimeline([sec(100), sec(200)]),
        fileTitles: ['Part 1', 'Part 2'],
        embedded: [
          const [],
          [ch('Two-A', 0), ch('Two-B', 60)],
        ],
      );
      expect([for (final x in c) (x.title, x.start)], [('Part 1', sec(0)), ('Two-A', sec(100)), ('Two-B', sec(160))]);
    });
  });

  group('moving between chapters', () {
    final c = [ch('1', 0), ch('2', 60), ch('3', 120)];

    test('the current chapter', () {
      expect(chapterIndexAt(c, sec(0)), 0);
      expect(chapterIndexAt(c, sec(59)), 0);
      expect(chapterIndexAt(c, sec(60)), 1);
      expect(chapterIndexAt(c, sec(999)), 2);
      expect(chapterIndexAt(const [], sec(5)), isNull);
      expect(chapterIndexAt([ch('late', 10)], sec(5)), isNull, reason: 'before the first chapter');
    });

    test('previous: back to this chapter\'s start, or the one before near its start', () {
      expect(previousChapterStart(c, sec(90)), sec(60));
      expect(previousChapterStart(c, sec(62)), sec(0));
      expect(previousChapterStart(c, sec(2)), sec(0));
    });

    test('next, and nothing after the last', () {
      expect(nextChapterStart(c, sec(10)), sec(60));
      expect(nextChapterStart(c, sec(130)), isNull);
    });
  });

  test('formatClock', () {
    expect(formatClock(sec(5)), '0:05');
    expect(formatClock(sec(125)), '2:05');
    expect(formatClock(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
  });
}
