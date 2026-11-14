import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../casset/casset_manifest.dart';
import '../casset/casset_package.dart';

/// Where one of the old app's audio files is now.
class LegacyAudio {
  const LegacyAudio({this.path, this.name, this.size = 0, this.inContainer = false});

  /// Null when it couldn't be found.
  final String? path;
  final String? name;
  final int size;

  /// In the app's own folder (the old app's Documents), so copying it is
  /// a clone that takes no space.
  final bool inContainer;

  static LegacyAudio fromJson(Object? j) {
    if (j is! Map) return const LegacyAudio();
    return LegacyAudio(
      path: j['path'] as String?,
      name: j['name'] as String?,
      size: (j['size'] as num?)?.toInt() ?? 0,
      inContainer: j['inContainer'] == true,
    );
  }
}

/// What the Swift app left behind when this app was installed over it
/// (same bundle ID): its library and collections as the JSON it saved in
/// UserDefaults, the newest position, where each book's audio is, and its
/// settings. Read by `LegacyLibrary` in ios/Runner/AppDelegate.swift.
class LegacySnapshot {
  const LegacySnapshot({
    required this.libraryJson,
    this.groupsJson,
    this.pendingJson,
    required this.documents,
    this.audio = const {},
    this.settings = const {},
    this.freeBytes,
  });

  final String libraryJson;
  final String? groupsJson;
  final String? pendingJson;

  /// The old app's Documents folder, where its pictures are.
  final String documents;

  /// By book ID as the old app wrote it (upper case).
  final Map<String, LegacyAudio> audio;
  final Map<String, Object?> settings;
  final int? freeBytes;

  static LegacySnapshot? fromChannel(Map<String, Object?>? m) {
    final library = m?['library'];
    if (m == null || library is! String) return null;
    return LegacySnapshot(
      libraryJson: library,
      groupsJson: m['groups'] as String?,
      pendingJson: m['pending'] as String?,
      documents: m['documents'] as String? ?? '',
      audio: {
        if (m['audio'] case final Map<Object?, Object?> a)
          for (final MapEntry(:key, :value) in a.entries)
            if (key is String) key: LegacyAudio.fromJson(value),
      },
      settings: {
        if (m['settings'] case final Map<Object?, Object?> s)
          for (final MapEntry(:key, :value) in s.entries)
            if (key is String) key: value,
      },
      freeBytes: (m['freeBytes'] as num?)?.toInt(),
    );
  }
}

/// The old library as an export, so it goes through the same tested
/// import as a `.casset` file.
class LegacyLibrary {
  LegacyLibrary._(this.manifest, this._paths, this._sizes, this.tooBig);

  final CassetManifest manifest;

  /// Package path (`books/<id>/<name>`) → file on disk.
  final Map<String, String> _paths;
  final Map<String, int> _sizes;

  /// Titles of books left without audio because there wasn't room.
  final List<String> tooBig;

  /// Left free, so the phone doesn't fill up completely.
  static const reserveBytes = 1 << 30;

  /// Converts the Swift app's JSON. Dates are Swift's default encoding
  /// (seconds since 2001); IDs are upper-case UUIDs. Books whose audio
  /// can't be found, or that don't fit in [LegacySnapshot.freeBytes], are
  /// kept with no audio.
  static LegacyLibrary convert(LegacySnapshot s, {DateTime Function()? now}) {
    final Object? decoded;
    try {
      decoded = jsonDecode(s.libraryJson);
    } on FormatException {
      throw const CassetFormatException('The old library couldn\'t be read.');
    }
    if (decoded is! List) throw const CassetFormatException('The old library couldn\'t be read.');
    final pending = _pending(s.pendingJson);

    final paths = <String, String>{}, sizes = <String, int>{};
    final tooBig = <String>[];
    var free = s.freeBytes == null ? null : s.freeBytes! - reserveBytes;
    final books = <CassetBook>[];
    for (final j in decoded) {
      if (j is! Map<String, Object?> || j['id'] is! String) continue;
      final id = j['id']! as String;
      final title = _str(j['title']).isEmpty ? 'Untitled' : _str(j['title']);
      final audio = s.audio[id] ?? const LegacyAudio();
      // The old app named its own copies by book ID; the title reads better.
      var fileName = audio.name ?? '$title.m4a';
      if (_uuidName.hasMatch(p.basenameWithoutExtension(fileName))) {
        fileName = '${title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim()}${p.extension(fileName)}';
      }
      final name = 'audio${p.extension(fileName).isEmpty ? '.m4a' : p.extension(fileName)}';
      if (audio.path case final path?) {
        final fits = audio.inContainer || free == null || audio.size <= free;
        if (fits) {
          paths['books/$id/$name'] = path;
          sizes['books/$id/$name'] = audio.size;
          if (!audio.inContainer && free != null) free -= audio.size;
        } else {
          tooBig.add(title);
        }
      }

      final pictures = <CassetPicture, String>{};
      for (final (picture, key) in [
        (CassetPicture.artwork, 'artworkFilename'),
        (CassetPicture.cover, 'customCoverArtFilename'),
        (CassetPicture.cassetteCover, 'customCassetteCoverArtFilename'),
        (CassetPicture.boxArt, 'cassetteBoxArtFilename'),
      ]) {
        final file = _str(j[key]);
        if (file.isEmpty || file.contains('/')) continue;
        pictures[picture] = file;
        paths['books/$id/$file'] = p.join(s.documents, file);
      }

      var position = _seconds(j['lastPosition']);
      var interacted = _date(j['lastInteracted']);
      if (pending != null && pending.id.toUpperCase() == id.toUpperCase()) {
        position = pending.position;
        if (interacted == null || pending.date.isAfter(interacted)) interacted = pending.date;
      }
      books.add(
        CassetBook(
          key: id,
          title: title,
          subtitle: _str(j['subtitle']),
          author: _str(j['author']),
          series: _str(j['series']),
          bookNumber: _str(j['bookNumber']),
          genre: _str(j['genre']),
          duration: _seconds(j['duration']),
          lastPosition: position,
          customColorHex: j['customColorHex'] as String?,
          customTextColorHex: j['customTextColorHex'] as String?,
          boxArtPrompt: _str(j['boxArtPrompt']),
          bookmarks: [
            if (j['bookmarks'] case final List<Object?> list)
              for (final m in list)
                if (m case final Map<String, Object?> m when m['time'] is num)
                  CassetBookmark(
                    id: m['id'] as String?,
                    time: _seconds(m['time']),
                    label: _str(m['label']),
                    colorName: _str(m['colorName']).isEmpty ? 'default' : _str(m['colorName']),
                    note: _str(m['note']),
                  ),
          ],
          pictures: pictures,
          files: [CassetFile(name: name, originalName: fileName)],
          dateAdded: _date(j['dateAdded']),
          lastInteracted: interacted,
          listenedAt: interacted,
        ),
      );
    }

    final manifest = CassetManifest(
      version: CassetManifest.currentVersion,
      exportDate: (now ?? DateTime.now)(),
      books: books,
      collections: _collections(s.groupsJson),
    );
    return LegacyLibrary._(manifest, paths, sizes, tooBig);
  }

  /// Manual collections only: the old app's series and author ones are
  /// made again automatically.
  static List<CassetCollection> _collections(String? json) {
    if (json == null) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    return [
      for (final g in decoded)
        if (g case final Map<String, Object?> g
            when g['name'] is String && (g['autoGroupType'] ?? 'none') == 'none' && g['isAutoSeries'] != true)
          CassetCollection(
            id: _str(g['id']),
            name: g['name']! as String,
            bookKeys: [
              if (g['bookIDs'] case final List<Object?> ids)
                for (final id in ids)
                  if (id is String) id,
            ],
          ),
    ];
  }

  static ({String id, Duration position, DateTime date})? _pending(String? json) {
    if (json == null) return null;
    try {
      final j = jsonDecode(json);
      if (j is! Map<String, Object?> || j['bookID'] is! String) return null;
      return (id: j['bookID']! as String, position: _seconds(j['position']), date: _date(j['date']) ?? DateTime.now());
    } on FormatException {
      return null;
    }
  }

  CassetPackage package(Future<void> Function(String from, String to) copy) => _LegacyPackage(this, copy);
}

class _LegacyPackage implements CassetPackage {
  _LegacyPackage(this.library, this.copy);
  final LegacyLibrary library;
  final Future<void> Function(String from, String to) copy;

  @override
  String get name => 'the old Cassette';

  @override
  Future<Uint8List?> read(String relative) async {
    if (relative == 'manifest.json') return Uint8List.fromList(utf8.encode(library.manifest.encode()));
    final path = library._paths[relative];
    if (path == null) return null;
    final f = File(path);
    return await f.exists() ? f.readAsBytes() : null;
  }

  @override
  Future<int?> sizeOf(String relative) async {
    final path = library._paths[relative];
    if (path == null) return null;
    final known = library._sizes[relative];
    if (known != null && known > 0) return known;
    final f = File(path);
    return await f.exists() ? f.length() : null;
  }

  /// None: reading a file that's only in iCloud Drive to check it would
  /// download it twice. A book from an earlier run is known by its ID.
  @override
  File? localFile(String relative) => null;

  @override
  Future<void> extract(String relative, File dest) async {
    final path = library._paths[relative];
    if (path == null) throw FileSystemException('Not found', relative);
    await copy(path, dest.path);
  }

  @override
  Future<void> close() async {}
}

final _uuidName = RegExp(r'^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$');

String _str(Object? v) => v is String ? v : '';
Duration _seconds(Object? v) => v is num && v.isFinite && v > 0 ? Duration(microseconds: (v * 1e6).round()) : Duration.zero;

/// Swift's default `Date` encoding: seconds since 2001-01-01 UTC.
DateTime? _date(Object? v) => v is num && v.isFinite
    ? DateTime.utc(2001).add(Duration(microseconds: (v * 1e6).round()))
    : (v is String ? DateTime.tryParse(v) : null);
