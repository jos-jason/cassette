import 'package:path/path.dart' as p;

import '../media/duration.dart';
import '../media/metadata/audio_metadata.dart';

/// Turning scanned audio files into proposed books (D3). Pure logic: no
/// file access, so every rule here is unit-tested.
///
/// Files in the same folder that look like parts of one book become a
/// [FileCluster], and the user chooses "one book" or "separate books"
/// for it. Everything else is one book per file, as in the Swift app.

/// An audio file read during the import scan.
class ScannedFile {
  ScannedFile({
    required this.path,
    required this.sizeBytes,
    required this.format,
    required this.duration,
    required this.metadata,
    this.chapterCount = 0,
    this.coverPath,
  });

  final String path;
  final int sizeBytes;
  final AudioFormat format;
  final Duration duration;
  final AudioMetadata metadata;

  /// Chapters embedded in the file.
  final int chapterCount;

  /// An image file found next to (or above) this file, used when the
  /// book has no embedded art.
  final String? coverPath;

  String get fileName => p.basename(path);
  String get folder => p.dirname(path);
  String get baseName => p.basenameWithoutExtension(path);

  /// The file's title tag, or its name.
  String get displayTitle => metadata.title ?? baseName;

  /// A recording timestamp (Voice Memos write one), when the date tag is
  /// a full date rather than just a year.
  DateTime? get recordedAt {
    final y = metadata.year;
    return y != null && y.length >= 10 ? DateTime.tryParse(y) : null;
  }
}

enum SkipReason {
  /// An Audible .aa/.aax file: encrypted, needs converting first.
  audible,

  /// An audio format Cassette doesn't play (D4).
  unsupportedFormat,

  /// Has a supported extension but couldn't be read.
  unreadable,

  /// The same audio is already in the library.
  duplicate,
}

class SkippedFile {
  const SkippedFile(this.path, this.reason, [this.detail]);
  final String path;
  final SkipReason reason;
  final String? detail;
}

/// Files in one folder that look like one book.
class FileCluster {
  FileCluster({required this.folder, required this.files, required this.title, required this.sameAlbum});

  final String folder;

  /// In play order.
  final List<ScannedFile> files;

  /// The book title if imported as one.
  final String title;

  /// Grouped by a shared album tag (strong evidence) rather than similar
  /// file names.
  final bool sameAlbum;

  /// The user's choice; one book unless they say otherwise.
  bool asOneBook = true;
}

/// A book about to be imported.
class ProposedBook {
  ProposedBook({required this.files, required this.title, this.author = '', this.genre = '', this.coverPath});

  /// In play order; each becomes a chapter when there are several.
  final List<ScannedFile> files;
  final String title;
  final String author;
  final String genre;
  final String? coverPath;

  Duration get duration => files.fold(Duration.zero, (sum, f) => sum + f.duration);
  int get sizeBytes => files.fold(0, (sum, f) => sum + f.sizeBytes);

  /// Chapter names for a multi-file book: each file's title, minus the
  /// book title when every one starts with it ("Tea with the Black
  /// Dragon - Chapter 03" becomes "Chapter 03").
  List<String> get fileTitles {
    final titles = [for (final f in files) f.displayTitle];
    if (files.length < 2) return titles;
    final prefix = title.toLowerCase();
    final stripped = [
      for (final t in titles)
        t.toLowerCase().startsWith(prefix) ? _trimSeparators(t.substring(prefix.length)) : null,
    ];
    return stripped.every((s) => s != null && s.isNotEmpty) ? stripped.cast<String>() : titles;
  }
}

class ImportPlan {
  ImportPlan({required this.singles, required this.clusters, required this.skipped});

  final List<ScannedFile> singles;
  final List<FileCluster> clusters;
  final List<SkippedFile> skipped;

  /// Whether to show the review screen: only when there's a question to
  /// ask or something to explain.
  bool get needsReview => clusters.isNotEmpty || skipped.isNotEmpty;

  List<ProposedBook> get books => [
        for (final c in clusters)
          if (c.asOneBook) _bookFromFiles(c.files, c.title) else ...c.files.map(_bookFromFile),
        ...singles.map(_bookFromFile),
      ];
}

/// Groups [files] into clusters and singles.
ImportPlan planImport(List<ScannedFile> files, {List<SkippedFile> skipped = const []}) {
  final byFolder = <String, List<ScannedFile>>{};
  for (final f in files) {
    byFolder.putIfAbsent(f.folder, () => []).add(f);
  }

  final clusters = <FileCluster>[];
  final singles = <ScannedFile>[];
  for (final MapEntry(key: folder, value: inFolder) in byFolder.entries) {
    // 1. A shared album tag.
    final byAlbum = <String, List<ScannedFile>>{};
    final noAlbum = <ScannedFile>[];
    for (final f in inFolder) {
      final album = f.metadata.album?.trim().toLowerCase();
      album == null || album.isEmpty ? noAlbum.add(f) : byAlbum.putIfAbsent(album, () => []).add(f);
    }
    for (final group in byAlbum.values) {
      if (group.length < 2) {
        singles.addAll(group);
        continue;
      }
      clusters.add(FileCluster(
        folder: folder,
        files: orderFiles(group),
        title: cleanTitle(group.first.metadata.album!),
        sameAlbum: true,
      ));
    }

    // 2. Untagged files whose names match once numbers and dates are
    // taken out ("Book - Part 1", "Book - Part 2").
    final byStem = <String, List<ScannedFile>>{};
    for (final f in noAlbum) {
      byStem.putIfAbsent(nameStem(f.baseName), () => []).add(f);
    }
    for (final MapEntry(key: stem, value: group) in byStem.entries) {
      if (group.length < 2) {
        singles.addAll(group);
        continue;
      }
      // Names that are only numbers ("01.mp3", "02.mp3") have an empty
      // stem: the folder names the book.
      final ordered = orderFiles(group);
      final prefix = stem.isEmpty ? '' : _trimSeparators(_commonPrefix([for (final f in ordered) f.displayTitle]));
      clusters.add(FileCluster(
        folder: folder,
        files: ordered,
        title: cleanTitle(prefix.length >= 3 ? prefix : p.basename(folder)),
        sameAlbum: false,
      ));
    }
  }
  singles.sort((a, b) => naturalCompare(a.path, b.path));
  clusters.sort((a, b) => naturalCompare(a.folder, b.folder));
  return ImportPlan(singles: singles, clusters: clusters, skipped: skipped);
}

ProposedBook _bookFromFile(ScannedFile f) => ProposedBook(
      files: [f],
      title: cleanTitle(f.metadata.bookTitle ?? f.baseName),
      author: _author([f]),
      genre: f.metadata.genre ?? '',
      coverPath: f.coverPath,
    );

ProposedBook _bookFromFiles(List<ScannedFile> files, String title) => ProposedBook(
      files: files,
      title: title,
      author: _author(files),
      genre: _mostCommon([for (final f in files) f.metadata.genre]) ?? '',
      coverPath: files.map((f) => f.coverPath).nonNulls.firstOrNull,
    );

/// The artist tag, as the Swift app uses; album artist as a fallback.
String _author(List<ScannedFile> files) =>
    _mostCommon([for (final f in files) f.metadata.artist ?? f.metadata.albumArtist]) ?? '';

String? _mostCommon(Iterable<String?> values) {
  final counts = <String, int>{};
  for (final v in values) {
    if (v != null && v.trim().isNotEmpty) counts[v.trim()] = (counts[v.trim()] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

// MARK: Ordering

/// Play order: disc and track numbers when every file has a track; else
/// recording dates when every file has one; else natural name order
/// ("Part 2" before "Part 10").
List<ScannedFile> orderFiles(List<ScannedFile> files) {
  final out = [...files];
  if (out.every((f) => f.metadata.track != null)) {
    out.sort((a, b) {
      final disc = (a.metadata.disc?.number ?? 0).compareTo(b.metadata.disc?.number ?? 0);
      if (disc != 0) return disc;
      final track = a.metadata.track!.number.compareTo(b.metadata.track!.number);
      return track != 0 ? track : naturalCompare(a.fileName, b.fileName);
    });
  } else if (out.every((f) => f.recordedAt != null)) {
    out.sort((a, b) => a.recordedAt!.compareTo(b.recordedAt!));
  } else {
    out.sort((a, b) => naturalCompare(a.fileName, b.fileName));
  }
  return out;
}

final _chunks = RegExp(r'\d+|\D+');

/// Compares strings so that embedded numbers sort by value, ignoring case.
int naturalCompare(String a, String b) {
  final ca = _chunks.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final cb = _chunks.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < ca.length && i < cb.length; i++) {
    final x = ca[i], y = cb[i];
    final nx = int.tryParse(x), ny = int.tryParse(y);
    final c = nx != null && ny != null ? nx.compareTo(ny) : x.compareTo(y);
    if (c != 0) return c;
  }
  return ca.length.compareTo(cb.length);
}

// MARK: Names

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec',
  'january', 'february', 'march', 'april', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
const _partWords = ['part', 'pt', 'chapter', 'ch', 'track', 'disc', 'disk', 'cd', 'episode', 'ep', 'side'];

/// A file name with numbers, dates and words like "part" or "chapter"
/// removed, so the parts of one book compare equal.
String nameStem(String baseName) {
  final words = baseName
      .toLowerCase()
      .replaceAll(RegExp(r'[\d_\-–—.,:;()\[\]#&+]+'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty && !_months.contains(w) && !_partWords.contains(w));
  return words.join(' ');
}

final _unabridged = RegExp(r'\s*[\(\[]\s*unabridged\s*[\)\]]|\s+-\s+unabridged\s*$', caseSensitive: false);

/// A book title without "(Unabridged)" and similar noise.
String cleanTitle(String title) {
  final t = _trimSeparators(title.replaceAll(_unabridged, ''));
  return t.isEmpty ? title.trim() : t;
}

String _trimSeparators(String s) => s.replaceAll(RegExp(r'^[\s\-–—_:,.]+|[\s\-–—_:,.]+$'), '');

/// The start every name shares, cut back to a whole word and without a
/// trailing number, month or "part" word ("Book - Part 1", "Book - Part 2"
/// give "Book").
String _commonPrefix(List<String> xs) {
  if (xs.isEmpty) return '';
  var prefix = xs.first;
  for (final x in xs.skip(1)) {
    var i = 0;
    while (i < prefix.length && i < x.length && prefix[i].toLowerCase() == x[i].toLowerCase()) {
      i++;
    }
    prefix = prefix.substring(0, i);
  }
  final word = RegExp(r'[\p{L}\p{N}]', unicode: true);
  final endsInWord = prefix.isNotEmpty && word.hasMatch(prefix[prefix.length - 1]);
  if (endsInWord && xs.any((x) => x.length > prefix.length && word.hasMatch(x[prefix.length]))) {
    prefix = prefix.replaceFirst(RegExp(r'[\p{L}\p{N}]+$', unicode: true), '');
  }
  var words = prefix.trimRight().split(RegExp(r'\s+'));
  while (words.isNotEmpty) {
    final last = words.last.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
    if (last.isEmpty || int.tryParse(last) != null || _months.contains(last) || _partWords.contains(last)) {
      words = words.sublist(0, words.length - 1);
    } else {
      break;
    }
  }
  return words.join(' ');
}
