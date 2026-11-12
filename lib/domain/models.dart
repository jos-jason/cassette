/// Core Cassette models. Pure Dart: no Flutter, no database, no file I/O.
///
/// Ported from the SwiftUI app (`Book`, `Bookmark`, `Chapter`, `BookGroup`),
/// reshaped for sync: every record has a stable string ID, and fast-changing
/// progress lives in its own [Progress] record instead of on [Book].
library;

/// Where a book's audio is, relative to this device.
enum AudioStatus {
  /// Audio is on this device (copied into the library or linked in place).
  local,

  /// The book is in the library, but its audio is only on the sync server.
  remoteOnly,

  /// Audio is downloading to this device.
  downloading,
}

/// How a book's audio file got onto this device (decision D1).
enum StorageMode {
  /// Copied into the app's managed library folder (default everywhere).
  managed,

  /// Left where the user keeps it; desktop only.
  linked,
}

class Book {
  const Book({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.series = '',
    this.bookNumber = '',
    this.genre = '',
    this.duration = Duration.zero,
    required this.dateAdded,
    required this.lastInteracted,
    this.customColorHex,
    this.customTextColorHex,
    this.boxArtPrompt = '',
    this.fingerprint,
    this.audioStatus = AudioStatus.local,
  });

  final String id;
  final String title;
  final String subtitle;
  final String author;
  final String series;

  /// Position in its series. Free text ("2", "2.5", "Prequel"), as in the
  /// Swift app; numeric values sort numerically.
  final String bookNumber;
  final String genre;
  final Duration duration;
  final DateTime dateAdded;

  /// Most recent add or play; drives the "Recent" sort.
  final DateTime lastInteracted;
  final String? customColorHex;
  final String? customTextColorHex;
  final String boxArtPrompt;

  /// Content fingerprint of the audio, used to recognise the same book on
  /// two devices. See `media/fingerprint.dart`.
  final String? fingerprint;
  final AudioStatus audioStatus;

  /// [bookNumber] as a number, or null when it isn't one.
  double? get bookNumberValue => double.tryParse(bookNumber.trim());

  Book copyWith({
    String? title,
    String? subtitle,
    String? author,
    String? series,
    String? bookNumber,
    String? genre,
    Duration? duration,
    DateTime? lastInteracted,
    String? Function()? customColorHex,
    String? Function()? customTextColorHex,
    String? boxArtPrompt,
    String? Function()? fingerprint,
    AudioStatus? audioStatus,
  }) {
    return Book(
      id: id,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      author: author ?? this.author,
      series: series ?? this.series,
      bookNumber: bookNumber ?? this.bookNumber,
      genre: genre ?? this.genre,
      duration: duration ?? this.duration,
      dateAdded: dateAdded,
      lastInteracted: lastInteracted ?? this.lastInteracted,
      customColorHex: customColorHex != null ? customColorHex() : this.customColorHex,
      customTextColorHex:
          customTextColorHex != null ? customTextColorHex() : this.customTextColorHex,
      boxArtPrompt: boxArtPrompt ?? this.boxArtPrompt,
      fingerprint: fingerprint != null ? fingerprint() : this.fingerprint,
      audioStatus: audioStatus ?? this.audioStatus,
    );
  }

  @override
  String toString() => 'Book($id, $title)';
}

/// Latest listening position for a book. Separate from [Book] because it
/// changes every few seconds, and sync resolves it by [listenedAt].
class Progress {
  const Progress({required this.bookId, required this.position, required this.listenedAt});

  final String bookId;
  final Duration position;
  final DateTime listenedAt;
}

/// Bookmark colors, matching the Swift app's `colorName` values.
enum BookmarkColor {
  defaultColor('default'),
  red('red'),
  orange('orange'),
  yellow('yellow'),
  green('green'),
  blue('blue'),
  purple('purple'),
  pink('pink');

  const BookmarkColor(this.storageName);

  /// The value stored on disk and in `.casset` manifests.
  final String storageName;

  static BookmarkColor fromStorageName(String name) =>
      values.firstWhere((c) => c.storageName == name, orElse: () => defaultColor);
}

class Bookmark {
  const Bookmark({
    required this.id,
    required this.bookId,
    required this.time,
    required this.label,
    this.color = BookmarkColor.defaultColor,
    this.note = '',
  });

  final String id;
  final String bookId;
  final Duration time;
  final String label;
  final BookmarkColor color;
  final String note;

  Bookmark copyWith({Duration? time, String? label, BookmarkColor? color, String? note}) {
    return Bookmark(
      id: id,
      bookId: bookId,
      time: time ?? this.time,
      label: label ?? this.label,
      color: color ?? this.color,
      note: note ?? this.note,
    );
  }
}

/// A chapter read from the audio file. Not stored or synced: chapters are
/// re-read from the file, as in the Swift app.
class Chapter {
  const Chapter({required this.title, required this.start});

  final String title;
  final Duration start;
}

/// Kind of automatic collection.
enum AutoGroupType { series, author }

/// A collection of books. Manual collections are stored and synced;
/// automatic series/author collections are computed (see `collections.dart`)
/// so they never need syncing or cleanup.
class BookGroup {
  const BookGroup({
    required this.id,
    required this.name,
    this.bookIds = const [],
    this.autoGroupType,
  });

  final String id;
  final String name;
  final List<String> bookIds;

  /// Null for a manual collection.
  final AutoGroupType? autoGroupType;

  bool get isAuto => autoGroupType != null;
}
