import 'dart:convert';

/// The `manifest.json` of a `.casset` export.
///
/// - **v1** (the Swift app's first format): one audio file per book at
///   `books/<id>/audio.<ext>`, pictures as `artwork.jpg`, `cover.jpg`,
///   `cassettecover.jpg`, `boxart.jpg`. A folder, not a zip.
/// - **v2** (Swift, 2026-11-12): adds `subtitle`, `bookNumber` and stable
///   bookmark IDs.
/// - **v3** (this app): a zip. Every v2 key is still written, so the
///   shape stays familiar, plus `files` for books made of several audio
///   files, the dates, and `collections`. Pictures keep their real
///   extension.
///
/// Times are in seconds, as in the Swift app.
class CassetManifest {
  const CassetManifest({required this.version, required this.exportDate, required this.books, this.collections = const []});

  static const currentVersion = 3;

  final int version;
  final DateTime exportDate;

  /// In the manifest's order (Swift writes them sorted by ID).
  final List<CassetBook> books;
  final List<CassetCollection> collections;

  static CassetManifest parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const CassetFormatException('The manifest isn\'t valid JSON.');
    }
    if (json is! Map<String, Object?>) throw const CassetFormatException('The manifest isn\'t a JSON object.');
    final version = _int(json['version']) ?? 1;
    if (version > currentVersion) {
      throw const CassetFormatException('This file was made by a newer version of Cassette. Update the app to open it.');
    }
    final books = json['books'];
    if (books is! Map<String, Object?>) throw const CassetFormatException('The manifest lists no books.');
    final keys = books.keys.toList()..sort();
    return CassetManifest(
      version: version,
      exportDate: _date(json['exportDate']) ?? DateTime.now(),
      books: [
        for (final key in keys)
          if (books[key] case final Map<String, Object?> b) CassetBook._fromJson(key, b),
      ],
      collections: [
        if (json['collections'] case final List<Object?> list)
          for (final c in list)
            if (c case final Map<String, Object?> m) CassetCollection._fromJson(m),
      ],
    );
  }

  String encode() => const JsonEncoder.withIndent('  ').convert({
    'version': version,
    'exportDate': _iso(exportDate),
    'books': {for (final b in books) b.key: b._toJson()},
    if (collections.isNotEmpty) 'collections': [for (final c in collections) c._toJson()],
  });
}

class CassetBook {
  const CassetBook({
    required this.key,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.series = '',
    this.bookNumber = '',
    this.genre = '',
    this.duration = Duration.zero,
    this.lastPosition = Duration.zero,
    this.customColorHex,
    this.customTextColorHex,
    this.boxArtPrompt = '',
    this.bookmarks = const [],
    this.pictures = const {},
    this.files = const [],
    this.dateAdded,
    this.lastInteracted,
    this.listenedAt,
  });

  /// The book's ID, and its folder under `books/`.
  final String key;
  final String title, subtitle, author, series, bookNumber, genre;
  final Duration duration, lastPosition;
  final String? customColorHex, customTextColorHex;
  final String boxArtPrompt;
  final List<CassetBookmark> bookmarks;

  /// Which pictures the book has, by their file name in its folder.
  final Map<CassetPicture, String> pictures;

  /// The audio, in play order. One `audio.<ext>` for Swift exports.
  final List<CassetFile> files;

  /// v3 only; null in Swift exports.
  final DateTime? dateAdded, lastInteracted, listenedAt;

  static CassetBook _fromJson(String key, Map<String, Object?> j) {
    final files = <CassetFile>[
      if (j['files'] case final List<Object?> list)
        for (final f in list)
          if (f case final Map<String, Object?> m when m['name'] is String) CassetFile._fromJson(m),
    ];
    if (files.isEmpty) {
      final ext = _str(j['audioFileExtension']);
      files.add(CassetFile(name: 'audio.${ext.isEmpty ? 'm4a' : ext}'));
    }
    return CassetBook(
      key: key,
      title: _str(j['title']).isEmpty ? 'Untitled' : _str(j['title']),
      subtitle: _str(j['subtitle']),
      author: _str(j['author']),
      series: _str(j['series']),
      bookNumber: _str(j['bookNumber']),
      genre: _str(j['genre']),
      duration: _seconds(j['duration']),
      lastPosition: _seconds(j['lastPosition']),
      customColorHex: j['customColorHex'] as String?,
      customTextColorHex: j['customTextColorHex'] as String?,
      boxArtPrompt: _str(j['boxArtPrompt']),
      bookmarks: [
        if (j['bookmarks'] case final List<Object?> list)
          for (final b in list)
            if (b case final Map<String, Object?> m when m['time'] is num) CassetBookmark._fromJson(m),
      ],
      pictures: {
        for (final p in CassetPicture.values)
          if (j[p.flag] == true) p: _str(j[p.fileKey]).isEmpty ? '${p.baseName}.jpg' : _str(j[p.fileKey]),
      },
      files: files,
      dateAdded: _date(j['dateAdded']),
      lastInteracted: _date(j['lastInteracted']),
      listenedAt: _date(j['listenedAt']),
    );
  }

  Map<String, Object?> _toJson() {
    final first = files.firstOrNull?.name ?? 'audio.m4a';
    final dot = first.lastIndexOf('.');
    return {
      'title': title,
      'subtitle': subtitle,
      'author': author,
      'series': series,
      'bookNumber': bookNumber,
      'genre': genre,
      'duration': duration.inMicroseconds / 1e6,
      'lastPosition': lastPosition.inMicroseconds / 1e6,
      'customColorHex': ?customColorHex,
      'customTextColorHex': ?customTextColorHex,
      'boxArtPrompt': boxArtPrompt,
      'bookmarks': [for (final b in bookmarks) b._toJson()],
      for (final p in CassetPicture.values) p.flag: pictures.containsKey(p),
      for (final MapEntry(:key, :value) in pictures.entries) key.fileKey: value,
      'audioFileExtension': dot < 0 ? 'm4a' : first.substring(dot + 1),
      'files': [for (final f in files) f._toJson()],
      if (dateAdded case final d?) 'dateAdded': _iso(d),
      if (lastInteracted case final d?) 'lastInteracted': _iso(d),
      if (listenedAt case final d?) 'listenedAt': _iso(d),
    };
  }
}

/// A book's pictures, with the Swift manifest's flag and file name.
enum CassetPicture {
  artwork('hasArtwork', 'artwork'),
  cover('hasCustomCover', 'cover'),
  cassetteCover('hasCassetteCover', 'cassettecover'),
  boxArt('hasBoxArt', 'boxart');

  const CassetPicture(this.flag, this.baseName);
  final String flag;
  final String baseName;

  /// v3: the file's name, since it may be a PNG.
  String get fileKey => '${baseName}File';
}

class CassetFile {
  const CassetFile({required this.name, this.originalName, this.title = '', this.duration});

  /// Name in the book's folder.
  final String name;

  /// The name it was imported with.
  final String? originalName;

  /// Chapter name, for a book made of several files.
  final String title;
  final Duration? duration;

  static CassetFile _fromJson(Map<String, Object?> j) => CassetFile(
    name: j['name']! as String,
    originalName: j['originalName'] as String?,
    title: _str(j['title']),
    duration: j['durationMs'] is num ? Duration(milliseconds: (j['durationMs']! as num).round()) : null,
  );

  Map<String, Object?> _toJson() => {'name': name, 'originalName': ?originalName, 'title': title, if (duration case final d?) 'durationMs': d.inMilliseconds};
}

class CassetBookmark {
  const CassetBookmark({this.id, required this.time, required this.label, this.colorName = 'default', this.note = ''});

  /// Missing in v1 exports.
  final String? id;
  final Duration time;
  final String label;
  final String colorName;
  final String note;

  static CassetBookmark _fromJson(Map<String, Object?> j) => CassetBookmark(
    id: j['id'] as String?,
    time: _seconds(j['time']),
    label: _str(j['label']),
    colorName: _str(j['colorName']).isEmpty ? 'default' : _str(j['colorName']),
    note: _str(j['note']),
  );

  Map<String, Object?> _toJson() => {'id': ?id, 'time': time.inMicroseconds / 1e6, 'label': label, 'colorName': colorName, 'note': note};
}

/// A manual collection (v3). Swift exports don't carry collections.
class CassetCollection {
  const CassetCollection({required this.id, required this.name, required this.bookKeys});
  final String id;
  final String name;
  final List<String> bookKeys;

  static CassetCollection _fromJson(Map<String, Object?> j) => CassetCollection(
    id: _str(j['id']),
    name: _str(j['name']),
    bookKeys: [
      if (j['bookIDs'] case final List<Object?> ids)
        for (final id in ids)
          if (id is String) id,
    ],
  );

  Map<String, Object?> _toJson() => {'id': id, 'name': name, 'bookIDs': bookKeys};
}

class CassetFormatException implements Exception {
  const CassetFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

String _str(Object? v) => v is String ? v : '';
int? _int(Object? v) => v is num ? v.toInt() : null;
Duration _seconds(Object? v) => v is num && v.isFinite && v > 0 ? Duration(microseconds: (v * 1e6).round()) : Duration.zero;

/// Swift's `.iso8601` strategy: `2026-11-12T10:00:00Z`, no fractions.
String _iso(DateTime d) => '${d.toUtc().toIso8601String().split('.').first.replaceFirst(RegExp(r'Z$'), '')}Z';
DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;
