/// A book's files laid end to end, so the app can talk about one position
/// in the whole book while the player works file by file (D3: a folder of
/// tracks imported as one book).
class BookTimeline {
  BookTimeline(List<Duration> fileDurations) : _durations = List.unmodifiable(fileDurations) {
    final starts = <Duration>[];
    var start = Duration.zero;
    for (final d in _durations) {
      starts.add(start);
      start += d;
    }
    _starts = starts;
    total = start;
  }

  final List<Duration> _durations;
  late final List<Duration> _starts;
  late final Duration total;

  int get fileCount => _durations.length;

  /// Where file [index] begins in the book.
  Duration startOf(int index) => _starts[index];

  /// The position in the book of [offset] into file [index].
  Duration toBook(int index, Duration offset) =>
      index < 0 || index >= _starts.length ? offset : _starts[index] + offset;

  /// The file and offset for book position [position], clamped to the
  /// book. A position exactly on a boundary is the start of the next file.
  (int index, Duration offset) toFile(Duration position) {
    if (_durations.isEmpty) return (0, position);
    if (position <= Duration.zero) return (0, Duration.zero);
    for (var i = _durations.length - 1; i >= 0; i--) {
      if (position >= _starts[i]) {
        final offset = position - _starts[i];
        // Past the end of the last file: stay at its end (when its length
        // is known).
        final last = i == _durations.length - 1 && _durations[i] > Duration.zero;
        return (i, last && offset > _durations[i] ? _durations[i] : offset);
      }
    }
    return (0, position);
  }
}
