import '../domain/models.dart';
import 'book_timeline.dart';

/// A whole book's chapters, in book time (D3).
///
/// One file: its embedded chapters. Several files: one chapter per file,
/// named by the file's title, except that a file with chapters of its own
/// contributes those instead, shifted to where the file starts.
List<Chapter> bookChapters({
  required BookTimeline timeline,
  required List<String> fileTitles,
  required List<List<Chapter>> embedded,
}) {
  if (timeline.fileCount == 1) return [...embedded.first]..sort((a, b) => a.start.compareTo(b.start));
  final out = <Chapter>[];
  for (var i = 0; i < timeline.fileCount; i++) {
    final start = timeline.startOf(i);
    final own = i < embedded.length ? embedded[i] : const <Chapter>[];
    if (own.length > 1) {
      out.addAll([for (final c in own) Chapter(title: c.title, start: start + c.start)]);
    } else {
      out.add(Chapter(title: i < fileTitles.length && fileTitles[i].isNotEmpty ? fileTitles[i] : 'Part ${i + 1}', start: start));
    }
  }
  return out;
}

/// The chapter playing at [position]: the last one that has started.
int? chapterIndexAt(List<Chapter> chapters, Duration position) {
  int? found;
  for (var i = 0; i < chapters.length; i++) {
    if (chapters[i].start <= position) {
      found = i;
    } else {
      break;
    }
  }
  return found;
}

/// Where "previous chapter" goes: the start of the current chapter if
/// it's been playing for more than [grace] (like a CD player), otherwise
/// the start of the one before.
Duration previousChapterStart(List<Chapter> chapters, Duration position, {Duration grace = const Duration(seconds: 3)}) {
  final i = chapterIndexAt(chapters, position);
  if (i == null) return Duration.zero;
  if (position - chapters[i].start > grace || i == 0) return chapters[i].start;
  return chapters[i - 1].start;
}

/// The start of the next chapter, or null in the last one.
Duration? nextChapterStart(List<Chapter> chapters, Duration position) {
  final i = chapterIndexAt(chapters, position);
  final next = (i ?? -1) + 1;
  return next < chapters.length ? chapters[next].start : null;
}
