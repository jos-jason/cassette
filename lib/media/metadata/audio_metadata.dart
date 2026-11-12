import 'dart:typed_data';

/// Embedded cover art: the image bytes as stored in the file.
class Artwork {
  const Artwork(this.bytes, this.mimeType);

  final Uint8List bytes;

  /// `image/jpeg`, `image/png`, or null when the file doesn't say and the
  /// bytes aren't recognisable.
  final String? mimeType;

  /// Image type from the bytes themselves, which is more reliable than tags.
  static String? sniffMime(Uint8List b) {
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
    if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
    return null;
  }
}

/// A track number like "3/12".
class TrackNumber {
  const TrackNumber(this.number, [this.total]);

  final int number;
  final int? total;

  static TrackNumber? parse(String? value) {
    if (value == null) return null;
    final parts = value.split('/');
    final n = int.tryParse(parts.first.trim());
    if (n == null) return null;
    return TrackNumber(n, parts.length > 1 ? int.tryParse(parts[1].trim()) : null);
  }

  @override
  String toString() => total == null ? '$number' : '$number/$total';
}

/// Tags read from an audio file. Every field is optional; values are
/// trimmed and empty strings become null.
///
/// Raw tags, not book fields: deciding that an MP3's album is the book's
/// title, say, happens at import (see [bookTitle] and [bookAuthor]).
class AudioMetadata {
  const AudioMetadata({
    this.title,
    this.album,
    this.artist,
    this.albumArtist,
    this.composer,
    this.genre,
    this.year,
    this.comment,
    this.track,
    this.disc,
    this.artwork,
  });

  static const empty = AudioMetadata();

  final String? title;
  final String? album;
  final String? artist;
  final String? albumArtist;

  /// Often the narrator in audiobook files.
  final String? composer;
  final String? genre;
  final String? year;
  final String? comment;
  final TrackNumber? track;
  final TrackNumber? disc;
  final Artwork? artwork;

  /// The book title, using the Swift app's rule: the album name when there
  /// is one (for audiobooks the title tag is often a chapter or part name),
  /// then the title tag. Null means "use the file name".
  String? get bookTitle => album ?? title;

  /// The book author, using the Swift app's rule: the artist tag.
  String? get bookAuthor => artist;
}

/// Trims and turns empty strings into null.
String? clean(String? v) {
  final t = v?.trim();
  return t == null || t.isEmpty ? null : t;
}
