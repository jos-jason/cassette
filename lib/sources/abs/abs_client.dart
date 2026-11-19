import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
    final server = AbsServer(
      id: id ?? const Uuid().v4(),
      url: base.toString(),
      username: user['username'] as String? ?? username,
      userId: user['id'] as String? ?? '',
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
