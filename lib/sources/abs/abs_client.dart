import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'abs_models.dart';

/// Something went wrong talking to an Audiobookshelf server. [message] is
/// written for the person using the app.
class AbsException implements Exception {
  const AbsException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The password is wrong, or the sign-in has run out: sign in again.
class AbsAuthException extends AbsException {
  const AbsAuthException(super.message);
}

/// A download was stopped on purpose.
class AbsDownloadCancelled extends AbsException {
  const AbsDownloadCancelled() : super('Download stopped.');
}

/// The server couldn't be reached at all (off, wrong address, no network).
class AbsUnreachableException extends AbsException {
  const AbsUnreachableException(super.message);
}

/// Turns what someone typed into a server address: adds `http://` for
/// addresses on the home network and `https://` for the rest, and drops
/// a trailing slash. Null when it isn't an address.
Uri? normalizeServerAddress(String input) {
  var s = input.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = '${isLocalHost(s.split(RegExp('[:/]')).first) ? 'http' : 'https'}://$s';
  final u = Uri.tryParse(s);
  if (u == null || u.host.isEmpty || !(u.scheme == 'http' || u.scheme == 'https')) return null;
  final path = u.path.endsWith('/') ? u.path.substring(0, u.path.length - 1) : u.path;
  return u.replace(path: path, query: null, fragment: null);
}

/// Addresses that are on this device or the home network: localhost,
/// `.local` names, private and link-local IPv4 and IPv6 addresses. A
/// password sent to one of these over plain `http` stays at home.
bool isLocalHost(String host) {
  final h = host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
  if (h == 'localhost' || h.endsWith('.local') || h.endsWith('.localhost') || h.endsWith('.lan') || h.endsWith('.home.arpa')) return true;
  final ip = InternetAddress.tryParse(h);
  if (ip == null) return !h.contains('.'); // a bare name like "nas"
  if (ip.isLoopback || ip.isLinkLocal) return true;
  if (ip.type == InternetAddressType.IPv4) {
    final b = ip.rawAddress;
    return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || (b[0] == 192 && b[1] == 168) || (b[0] == 100 && b[1] >= 64 && b[1] < 128);
  }
  return (ip.rawAddress[0] & 0xFE) == 0xFC; // fc00::/7, unique local
}

/// Talks to one Audiobookshelf server as one account.
///
/// Every request carries the access token. When the server says it has
/// run out (401), the refresh token gets a new pair, which is handed to
/// [onTokens] to be saved (the old refresh token stops working), and the
/// request is sent again. Several requests failing at once share one
/// refresh.
/// The ID Cassette gives an account on a server: the same on every
/// device that signs in to it, so its books are the same books when the
/// library syncs, whatever address each device uses. Built from the
/// server's ID for the account, which is a UUID on every server since
/// 2.3; older ones used short IDs like "root", so the address goes in too.
String stableServerId(Uri address, String userId) {
  if (userId.isEmpty) return const Uuid().v4();
  final key = userId.length >= 32 ? 'abs-user:$userId' : 'abs-user:${address.toString().toLowerCase()}|$userId';
  return sha256.convert(utf8.encode(key)).toString().substring(0, 24);
}

class AbsClient {
  AbsClient(this.server, AbsTokens tokens, {http.Client? client, this.onTokens, this.timeout = const Duration(seconds: 20)})
      : _tokens = tokens,
        _http = client ?? http.Client();

  final AbsServer server;
  final void Function(AbsTokens tokens)? onTokens;
  final Duration timeout;
  final http.Client _http;
  AbsTokens _tokens;
  Future<AbsTokens>? _refreshing;

  AbsTokens get tokens => _tokens;
  Uri get _base => Uri.parse(server.url);

  // MARK: Signing in

  /// Checks the address is an Audiobookshelf server that takes a user name
  /// and password, then signs in. Returns the server (with a new Cassette
  /// ID) and its tokens.
  static Future<(AbsServer, AbsTokens)> signIn(String address, String username, String password,
      {http.Client? client, String? id, Duration timeout = const Duration(seconds: 20)}) async {
    final base = normalizeServerAddress(address);
    if (base == null) throw const AbsException('That isn\'t a server address.');
    final c = client ?? http.Client();
    final host = base.host;

    final Map<String, Object?> status;
    try {
      final r = await c.get(_join(base, '/status')).timeout(timeout);
      final j = r.statusCode == 200 ? _decode(r.body) : null;
      if (j is! Map<String, Object?> || j['app'] != 'audiobookshelf') {
        throw AbsException('$host doesn\'t look like an Audiobookshelf server.');
      }
      status = j;
    } on AbsException {
      rethrow;
    } catch (e) {
      throw _unreachable(host, e);
    }
    if (status['isInit'] == false) throw AbsException('The server at $host hasn\'t been set up yet. Open it in a browser first.');
    final methods = status['authMethods'];
    if (methods is List && !methods.contains('local')) {
      throw AbsException('$host only allows signing in through another website (single sign-on), which Cassette can\'t do yet.');
    }

    final http.Response r;
    try {
      r = await c
          .post(_join(base, '/login'),
              headers: {'Content-Type': 'application/json', 'x-return-tokens': 'true'},
              body: jsonEncode({'username': username, 'password': password}))
          .timeout(timeout);
    } catch (e) {
      throw _unreachable(host, e);
    }
    if (r.statusCode == 401) throw const AbsAuthException('Wrong user name or password.');
    if (r.statusCode == 429) throw const AbsException('Too many tries. Wait a few minutes and try again.');
    if (r.statusCode != 200) throw AbsException('$host said no (${r.statusCode}).');
    final j = _decode(r.body);
    final user = j is Map ? j['user'] : null;
    if (user is! Map) throw AbsException('$host gave an answer Cassette doesn\'t understand.');
    // Servers before 2.26 only have the old long-lived `token`.
    final access = (user['accessToken'] ?? user['token']) as String?;
    if (access == null) throw AbsException('$host didn\'t sign Cassette in.');
    final settings = j is Map && j['serverSettings'] is Map ? j['serverSettings'] as Map : const {};
    final permissions = user['permissions'] is Map ? user['permissions'] as Map : const {};
    final userId = user['id'] as String? ?? '';
    final server = AbsServer(
      id: id ?? stableServerId(base, userId),
      url: base.toString(),
      username: user['username'] as String? ?? username,
      userId: userId,
      serverVersion: (settings['version'] ?? status['serverVersion']) as String? ?? '',
      canDownload: permissions['download'] != false,
    );
    return (server, AbsTokens(access: access, refresh: user['refreshToken'] as String?));
  }

  /// Ends this sign-in on the server (best effort: the server may be
  /// unreachable, and the tokens are forgotten here either way).
  Future<void> signOut() async {
    try {
      await _http
          .post(_join(_base, '/logout'), headers: {'Authorization': 'Bearer ${_tokens.access}', 'x-refresh-token': ?_tokens.refresh})
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  // MARK: Reading

  /// The server's book libraries this account can see.
  Future<List<AbsLibrary>> libraries() async {
    final j = await _getJson('/api/libraries');
    return [
      if (j is Map && j['libraries'] is List)
        for (final l in j['libraries'] as List)
          if (AbsLibrary.fromJson(l) case final lib? when lib.isBooks) lib,
    ];
  }

  /// Whether this account may download books now (the server's owner
  /// can change it).
  Future<bool> canDownload() async {
    final j = await _getJson('/api/me');
    final permissions = j is Map && j['permissions'] is Map ? j['permissions'] as Map : const {};
    return permissions['download'] != false;
  }

  /// One page of a library's books, by title.
  Future<({List<AbsBook> books, int total})> page(String libraryId, {int page = 0, int limit = 200}) async {
    final j = await _getJson('/api/libraries/$libraryId/items', {
      'minified': '1',
      'limit': '$limit',
      'page': '$page',
      'sort': 'media.metadata.title',
    });
    if (j is! Map) throw AbsException('${server.displayName} gave an answer Cassette doesn\'t understand.');
    return (
      books: [
        if (j['results'] is List)
          for (final i in j['results'] as List)
            ?AbsBook.fromJson(i),
      ],
      total: (j['total'] as num?)?.toInt() ?? 0,
    );
  }

  /// Every book in a library, a page at a time.
  Future<List<AbsBook>> allBooks(String libraryId, {int pageSize = 200}) async {
    final out = <AbsBook>[];
    for (var p = 0;; p++) {
      final r = await page(libraryId, page: p, limit: pageSize);
      out.addAll(r.books);
      if (r.books.isEmpty || out.length >= r.total) return out;
    }
  }

  /// One book in full (description, series list, files).
  Future<AbsBook> book(String itemId) async {
    final b = AbsBook.fromJson(await _getJson('/api/items/$itemId', {'expanded': '1'}));
    if (b == null) throw AbsException('${server.displayName} gave an answer Cassette doesn\'t understand.');
    return b;
  }

  /// A book's cover as JPEG, [width] pixels wide; null when it has none.
  Future<Uint8List?> cover(String itemId, {int width = 600}) async {
    final r = await _send((headers) => _http.get(_join(_base, '/api/items/$itemId/cover', {'width': '$width', 'format': 'jpeg'}), headers: headers));
    if (r.statusCode == 404) return null;
    _check(r);
    return r.bodyBytes;
  }

  // MARK: Listening

  /// Opens a play session: the server says which files to stream (played
  /// as they are when [mimeTypes] covers them), the chapters, and where
  /// this account is in the book. Opening one closes this device's
  /// previous session.
  Future<AbsSession> play(String itemId, {required String deviceId, String clientVersion = '', List<String> mimeTypes = absPlayableMimeTypes}) async {
    final r = await _send((headers) => _http.post(
          _join(_base, '/api/items/$itemId/play'),
          headers: {...headers, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'deviceInfo': {'deviceId': deviceId, 'clientName': 'Cassette', 'clientVersion': clientVersion},
            'forceDirectPlay': false,
            'forceTranscode': false,
            'supportedMimeTypes': mimeTypes,
            'mediaPlayer': 'cassette',
          }),
        ));
    _check(r);
    final session = AbsSession.fromJson(_decode(r.body), _base);
    if (session == null) throw AbsException('${server.displayName} couldn\'t play that book.');
    return session;
  }

  /// Tells the server where the book is, and how long was listened since
  /// the last sync. Also updates this account's place in the book.
  Future<void> syncSession(String sessionId, {required Duration position, required Duration listened, Duration? duration}) =>
      _postJson('/api/session/$sessionId/sync', _sessionBody(position, listened, duration));

  /// Ends a session (with a last sync).
  Future<void> closeSession(String sessionId, {required Duration position, required Duration listened, Duration? duration}) =>
      _postJson('/api/session/$sessionId/close', _sessionBody(position, listened, duration));

  Map<String, Object?> _sessionBody(Duration position, Duration listened, Duration? duration) => {
        'currentTime': position.inMicroseconds / 1e6,
        'timeListened': listened.inMicroseconds / 1e6,
        if (duration != null && duration > Duration.zero) 'duration': duration.inMicroseconds / 1e6,
      };

  /// This account's place in a book, or null when it hasn't started it.
  Future<AbsProgress?> progress(String itemId) async {
    final r = await _send((headers) => _http.get(_join(_base, '/api/me/progress/$itemId'), headers: headers));
    if (r.statusCode == 404) return null;
    _check(r);
    return AbsProgress.fromJson(_decode(r.body));
  }

  /// This account's bookmarks in a book.
  Future<List<AbsBookmark>> bookmarks(String itemId) async {
    final j = await _getJson('/api/me/bookmarks/$itemId');
    final list = j is List ? j : (j is Map && j['bookmarks'] is List ? j['bookmarks'] as List : const []);
    return [for (final b in list) ?AbsBookmark.fromJson(b)];
  }

  /// Bookmarks are known by their time in the book.
  Future<void> addBookmark(String itemId, Duration time, String title) =>
      _postJson('/api/me/item/$itemId/bookmark', {'time': _bookmarkSeconds(time), 'title': title});

  Future<void> renameBookmark(String itemId, Duration time, String title) => _sendJson(
      (headers, body) => _http.patch(_join(_base, '/api/me/item/$itemId/bookmark'), headers: headers, body: body),
      {'time': _bookmarkSeconds(time), 'title': title});

  Future<void> deleteBookmark(String itemId, Duration time) async {
    final r = await _send((headers) => _http.delete(_join(_base, '/api/me/item/$itemId/bookmark/${_bookmarkSeconds(time)}'), headers: headers));
    if (r.statusCode == 404) return; // already gone
    _check(r);
  }

  /// Sets this account's place in a book directly (for places made while
  /// the server couldn't be reached, and for downloaded books).
  Future<void> setPlace(String itemId, Duration position, {Duration? duration}) => _sendJson(
      (headers, body) => _http.patch(_join(_base, '/api/me/progress/$itemId'), headers: headers, body: body),
      {'currentTime': position.inMicroseconds / 1e6, if (duration != null && duration > Duration.zero) 'duration': duration.inMicroseconds / 1e6});

  // MARK: Downloading

  /// A book's audio files, in play order.
  Future<List<AbsAudioFile>> audioFiles(String itemId) async {
    final j = await _getJson('/api/items/$itemId', {'expanded': '1'});
    final media = j is Map && j['media'] is Map ? j['media'] as Map : const {};
    final files = [
      if (media['audioFiles'] case final List list)
        for (final f in list)
          if (AbsAudioFile.fromJson(f) case final file? when !file.excluded) file,
    ]..sort((a, b) => a.index.compareTo(b.index));
    return files;
  }

  /// Downloads one file into [part], carrying on from what's already in
  /// it (the server takes range requests), and reports each chunk to
  /// [onBytes]. [cancelled] is checked between chunks.
  Future<void> downloadFile(String itemId, String ino, File part, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    var from = await part.exists() ? await part.length() : 0;
    Future<http.StreamedResponse> request(String access) {
      final req = http.Request('GET', _join(_base, '/api/items/$itemId/file/$ino/download'))
        ..headers['Authorization'] = 'Bearer $access';
      if (from > 0) req.headers['Range'] = 'bytes=$from-';
      return _http.send(req).timeout(timeout);
    }

    http.StreamedResponse r;
    final before = _tokens;
    try {
      r = await request(before.access);
      if (r.statusCode == 401) {
        await r.stream.drain<void>();
        r = await request((await _refresh(before)).access);
      }
    } on AbsException {
      rethrow;
    } catch (e) {
      throw _unreachable(server.displayName, e);
    }
    if (r.statusCode == 401) throw _signInAgain();
    if (r.statusCode == 403) throw AbsException('${server.displayName} doesn\'t let ${server.username} download books.');
    if (r.statusCode == 416) return; // already complete
    if (r.statusCode != 200 && r.statusCode != 206) throw AbsException('${server.displayName} had a problem (${r.statusCode}).');
    // A server that ignores the range sends the whole file again.
    if (r.statusCode == 200 && from > 0) {
      from = 0;
      await part.writeAsBytes(const []);
    }
    await part.parent.create(recursive: true);
    final sink = part.openWrite(mode: from > 0 ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in r.stream.timeout(timeout)) {
        if (cancelled?.call() ?? false) throw const AbsDownloadCancelled();
        sink.add(chunk);
        onBytes?.call(chunk.length);
      }
      await sink.flush();
    } on AbsDownloadCancelled {
      rethrow;
    } on AbsException {
      rethrow;
    } catch (e) {
      throw _unreachable(server.displayName, e);
    } finally {
      await sink.close();
    }
  }

  /// Whole seconds, as Audiobookshelf's own apps keep them; the time is
  /// also how the server finds a bookmark again.
  static int _bookmarkSeconds(Duration time) => time.inSeconds;

  Future<void> _postJson(String path, Map<String, Object?> body) =>
      _sendJson((headers, b) => _http.post(_join(_base, path), headers: headers, body: b), body);

  Future<void> _sendJson(Future<http.Response> Function(Map<String, String> headers, String body) send, Map<String, Object?> body) async {
    final r = await _send((headers) => send({...headers, 'Content-Type': 'application/json'}, jsonEncode(body)));
    _check(r);
  }

  // MARK: Requests

  Future<Object?> _getJson(String path, [Map<String, String>? query]) async {
    final r = await _send((headers) => _http.get(_join(_base, path, query), headers: headers));
    _check(r);
    return _decode(r.body);
  }

  /// Sends a request; on a 401, refreshes the tokens once and sends it again.
  Future<http.Response> _send(Future<http.Response> Function(Map<String, String> headers) request) async {
    final before = _tokens;
    var r = await _guard(() => request({'Authorization': 'Bearer ${before.access}'}));
    if (r.statusCode != 401) return r;
    final fresh = await _refresh(before);
    r = await _guard(() => request({'Authorization': 'Bearer ${fresh.access}'}));
    if (r.statusCode == 401) throw _signInAgain();
    return r;
  }

  /// New tokens, unless another request already got them since [stale]
  /// was used.
  Future<AbsTokens> _refresh(AbsTokens stale) {
    if (!identical(_tokens, stale)) return Future.value(_tokens);
    return _refreshing ??= () async {
      try {
        final refresh = _tokens.refresh;
        if (refresh == null) throw _signInAgain();
        final r = await _guard(() => _http.post(_join(_base, '/auth/refresh'), headers: {'x-refresh-token': refresh}));
        if (r.statusCode == 401 || r.statusCode == 403) throw _signInAgain();
        _check(r);
        final j = _decode(r.body);
        final user = j is Map ? j['user'] : null;
        final access = user is Map ? user['accessToken'] as String? : null;
        if (access == null) throw _signInAgain();
        _tokens = AbsTokens(access: access, refresh: (user as Map)['refreshToken'] as String? ?? refresh);
        onTokens?.call(_tokens);
        return _tokens;
      } finally {
        _refreshing = null;
      }
    }();
  }

  Future<http.Response> _guard(Future<http.Response> Function() send) async {
    try {
      return await send().timeout(timeout);
    } catch (e) {
      throw _unreachable(server.displayName, e);
    }
  }

  void _check(http.Response r) {
    if (r.statusCode == 401) throw _signInAgain();
    if (r.statusCode == 403) throw AbsException('${server.displayName} doesn\'t let ${server.username} do that.');
    if (r.statusCode == 404) throw AbsException('That isn\'t on ${server.displayName} any more.');
    if (r.statusCode >= 400) throw AbsException('${server.displayName} had a problem (${r.statusCode}).');
  }

  AbsAuthException _signInAgain() => AbsAuthException('Sign in to ${server.displayName} again.');

  void close() => _http.close();
}

AbsUnreachableException _unreachable(String host, Object e) => AbsUnreachableException(
    e is TimeoutException ? '$host didn\'t answer in time.' : 'Couldn\'t reach $host. Check the address and that it\'s on.');

Uri _join(Uri base, String path, [Map<String, String>? query]) =>
    base.replace(path: '${base.path}$path', queryParameters: query == null || query.isEmpty ? null : query);

Object? _decode(String body) {
  try {
    return jsonDecode(body);
  } on FormatException {
    return null;
  }
}
