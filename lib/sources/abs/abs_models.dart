/// What Cassette knows about Audiobookshelf servers and their books.
/// Pure Dart: parsed from the server's JSON (checked against a real
/// 2.37 server; fixtures in `test/sources/abs/fixtures`).
library;

/// A server signed in to, with the account used. No secrets here: the
/// tokens are in the keychain ([AbsTokens]).
class AbsServer {
  const AbsServer({
    required this.id,
    required this.url,
    required this.username,
    required this.userId,
    this.serverVersion = '',
    this.canDownload = true,
  });

  /// Cassette's own ID for this server and account.
  final String id;

  /// The address, without a trailing slash (`http://192.168.1.20:13378`).
  final String url;
  final String username;
  final String userId;
  final String serverVersion;

  /// Whether the server lets this account download books.
  final bool canDownload;

  /// The address as people say it: no scheme, no default port.
  String get displayName {
    final u = Uri.parse(url);
    final port = u.hasPort && !((u.scheme == 'http' && u.port == 80) || (u.scheme == 'https' && u.port == 443)) ? ':${u.port}' : '';
    return '${u.host}$port${u.path}';
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'url': url,
        'username': username,
        'userId': userId,
        'serverVersion': serverVersion,
        'canDownload': canDownload,
      };

  static AbsServer? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['url'] is! String) return null;
    return AbsServer(
      id: j['id'] as String,
      url: j['url'] as String,
      username: j['username'] as String? ?? '',
      userId: j['userId'] as String? ?? '',
      serverVersion: j['serverVersion'] as String? ?? '',
      canDownload: j['canDownload'] != false,
    );
  }

  AbsServer copyWith({String? serverVersion, bool? canDownload}) => AbsServer(
        id: id,
        url: url,
        username: username,
        userId: userId,
        serverVersion: serverVersion ?? this.serverVersion,
        canDownload: canDownload ?? this.canDownload,
      );
}

/// How the app proves who it is. Servers from 2.26 on give a short-lived
/// access token and a refresh token that changes every time it's used;
/// older ones give one long-lived token and no refresh token.
class AbsTokens {
  const AbsTokens({required this.access, this.refresh});
  final String access;
  final String? refresh;

  Map<String, Object?> toJson() => {'access': access, if (refresh != null) 'refresh': refresh};

  static AbsTokens? fromJson(Object? j) =>
      j is Map && j['access'] is String ? AbsTokens(access: j['access'] as String, refresh: j['refresh'] as String?) : null;
}

/// One of a server's libraries. Only book libraries are shown (D9:
/// podcasts aren't in the first version).
class AbsLibrary {
  const AbsLibrary({required this.id, required this.name, required this.mediaType});
  final String id;
  final String name;
  final String mediaType;

  bool get isBooks => mediaType == 'book';

  static AbsLibrary? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    return AbsLibrary(id: j['id'] as String, name: j['name'] as String? ?? '', mediaType: j['mediaType'] as String? ?? 'book');
  }

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'mediaType': mediaType};
}

/// A book on a server, as listed (`minified=1`) or in full (`expanded=1`).
class AbsBook {
  const AbsBook({
    required this.id,
    required this.libraryId,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.narrator = '',
    this.series = '',
    this.seriesNumber = '',
    this.genres = const [],
    this.description = '',
    this.duration = Duration.zero,
    this.fileCount = 0,
    this.hasCover = false,
    required this.addedAt,
    required this.updatedAt,
  });

  final String id;
  final String libraryId;
  final String title;
  final String subtitle;
  final String author;
  final String narrator;

  /// The first series the book is in, and its number there.
  final String series;
  final String seriesNumber;
  final List<String> genres;
  final String description;
  final Duration duration;
  final int fileCount;
  final bool hasCover;
  final DateTime addedAt;

  /// When the server last changed the item (a new cover, new details).
  final DateTime updatedAt;

  static AbsBook? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    final media = j['media'] is Map ? j['media'] as Map : const {};
    final m = media['metadata'] is Map ? media['metadata'] as Map : const {};
    var (series, number) = ('', '');
    // Full items list series; listed ones say "Name #2".
    if (m['series'] case [final Map first, ...]) {
      series = _str(first['name']);
      number = _str(first['sequence']);
    } else if (m['seriesName'] case final String s when s.isNotEmpty) {
      (series, number) = parseSeriesName(s);
    }
    final author = _str(m['authorName']).isNotEmpty
        ? _str(m['authorName'])
        : [if (m['authors'] case final List a) for (final x in a) if (x is Map) _str(x['name'])].where((s) => s.isNotEmpty).join(', ');
    final narrator = _str(m['narratorName']).isNotEmpty
        ? _str(m['narratorName'])
        : [if (m['narrators'] case final List n) for (final x in n) if (x is String) x].join(', ');
    return AbsBook(
      id: j['id'] as String,
      libraryId: _str(j['libraryId']),
      title: _str(m['title']).isEmpty ? 'Untitled' : _str(m['title']),
      subtitle: _str(m['subtitle']),
      author: author,
      narrator: narrator,
      series: series,
      seriesNumber: number,
      genres: [if (m['genres'] case final List g) for (final x in g) if (x is String) x],
      description: _str(m['description']),
      duration: _seconds(media['duration']),
      fileCount: (media['numAudioFiles'] ?? media['numTracks'] ?? (media['audioFiles'] is List ? (media['audioFiles'] as List).length : 0)) as int? ?? 0,
      hasCover: media['coverPath'] is String,
      addedAt: _millis(j['addedAt']),
      updatedAt: _millis(j['updatedAt']),
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'libraryId': libraryId,
        'addedAt': addedAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'media': {
          'duration': duration.inMicroseconds / 1e6,
          'numAudioFiles': fileCount,
          if (hasCover) 'coverPath': '',
          'metadata': {
            'title': title,
            'subtitle': subtitle,
            'authorName': author,
            'narratorName': narrator,
            'series': [if (series.isNotEmpty) {'name': series, 'sequence': seriesNumber}],
            'genres': genres,
            'description': description,
          },
        },
      };
}

/// "Lighthouse Keepers #2" → ("Lighthouse Keepers", "2"). A name with no
/// number stays whole.
(String, String) parseSeriesName(String s) {
  final match = RegExp(r'^(.*?)\s+#(\S+)$').firstMatch(s.trim());
  return match == null ? (s.trim(), '') : (match.group(1)!, match.group(2)!);
}

String _str(Object? v) => v is String ? v : '';
Duration _seconds(Object? v) => v is num && v.isFinite && v > 0 ? Duration(microseconds: (v * 1e6).round()) : Duration.zero;
DateTime _millis(Object? v) => v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true) : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// Formats Cassette plays as they are (D4: M4B, M4A, MP3). Anything else
/// the server sends as a stream it converts itself.
const absPlayableMimeTypes = ['audio/mpeg', 'audio/mp4', 'audio/x-m4b', 'audio/x-m4a', 'audio/aac', 'audio/m4b'];

/// An open play session: what to stream, the chapters, and where this
/// account is in the book.
class AbsSession {
  const AbsSession({
    required this.id,
    required this.itemId,
    required this.tracks,
    required this.trackDurations,
    this.chapters = const [],
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.direct = true,
  });

  final String id;
  final String itemId;

  /// Each file's address, in play order. Direct play uses the server's
  /// public session address (`/public/session/<id>/track/<n>`), which
  /// needs no token while the session is open, so a token running out
  /// mid-book can't stop playback.
  final List<Uri> tracks;
  final List<Duration> trackDurations;

  /// (title, start) in book time.
  final List<(String, Duration)> chapters;

  /// Where the server says this account is.
  final Duration position;
  final Duration duration;

  /// Played as the files are, not converted on the fly.
  final bool direct;

  static AbsSession? fromJson(Object? j, Uri base) {
    if (j is! Map || j['id'] is! String || j['audioTracks'] is! List) return null;
    final id = j['id'] as String;
    final direct = j['playMethod'] == 0;
    final tracks = <Uri>[];
    final durations = <Duration>[];
    for (final t in j['audioTracks'] as List) {
      if (t is! Map) continue;
      final index = (t['index'] as num?)?.toInt() ?? tracks.length + 1;
      final content = t['contentUrl'] as String? ?? '';
      tracks.add(direct
          ? base.replace(path: '${base.path}/public/session/$id/track/$index')
          : base.replace(path: '${base.path}${Uri.parse(content).path}', query: Uri.parse(content).query.isEmpty ? null : Uri.parse(content).query));
      durations.add(_seconds(t['duration']));
    }
    if (tracks.isEmpty) return null;
    return AbsSession(
      id: id,
      itemId: _str(j['libraryItemId']),
      tracks: tracks,
      trackDurations: durations,
      chapters: [
        if (j['chapters'] case final List list)
          for (final c in list)
            if (c is Map && c['start'] is num) (_str(c['title']), _seconds(c['start'])),
      ],
      position: _seconds(j['currentTime']),
      duration: _seconds(j['duration']),
      direct: direct,
    );
  }
}

/// This account's place in a book on the server.
class AbsProgress {
  const AbsProgress({required this.position, required this.updatedAt, this.finished = false});
  final Duration position;
  final DateTime updatedAt;
  final bool finished;

  static AbsProgress? fromJson(Object? j) {
    if (j is! Map) return null;
    return AbsProgress(position: _seconds(j['currentTime']), updatedAt: _millis(j['lastUpdate']), finished: j['isFinished'] == true);
  }
}

/// A bookmark on the server: only a time (which is how it's found) and
/// a title. Cassette's colors and notes stay in Cassette.
class AbsBookmark {
  const AbsBookmark({required this.time, required this.title});
  final Duration time;
  final String title;

  static AbsBookmark? fromJson(Object? j) =>
      j is Map && j['time'] is num ? AbsBookmark(time: _seconds(j['time']), title: _str(j['title'])) : null;
}

/// One of a book's audio files on the server, for downloading.
class AbsAudioFile {
  const AbsAudioFile({required this.index, required this.ino, required this.fileName, required this.size, required this.duration, this.excluded = false});
  final int index;

  /// The server's ID for the file (its inode).
  final String ino;
  final String fileName;
  final int size;
  final Duration duration;
  final bool excluded;

  static AbsAudioFile? fromJson(Object? j) {
    if (j is! Map || j['ino'] == null) return null;
    final meta = j['metadata'] is Map ? j['metadata'] as Map : const {};
    return AbsAudioFile(
      index: (j['index'] as num?)?.toInt() ?? 0,
      ino: '${j['ino']}',
      fileName: _str(meta['filename']).isEmpty ? 'audio${_str(meta['ext'])}' : _str(meta['filename']),
      size: (meta['size'] as num?)?.toInt() ?? 0,
      duration: _seconds(j['duration']),
      excluded: j['exclude'] == true,
    );
  }
}
