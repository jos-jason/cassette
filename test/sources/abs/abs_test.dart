import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/sources/abs/abs_client.dart';
import 'package:cassette/sources/abs/abs_models.dart';
import 'package:cassette/sources/abs/abs_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// Real responses from an Audiobookshelf 2.37.2 server (tokens and paths
/// removed).
Map<String, Object?> fixture(String name) =>
    jsonDecode(File(p.join('test', 'sources', 'abs', 'fixtures', '$name.json')).readAsStringSync()) as Map<String, Object?>;

/// A small Audiobookshelf server: one account, rotating tokens, a library
/// of [bookCount] books served a page at a time, covers for some.
class FakeAbs {
  FakeAbs({this.bookCount = 5, this.oldServer = false, this.ssoOnly = false});

  final int bookCount;

  /// Before 2.26: a long-lived `token`, no refresh token.
  final bool oldServer;
  final bool ssoOnly;

  late HttpServer _server;
  String get url => 'http://127.0.0.1:${_server.port}';

  var _n = 0;
  String access = '';
  String refresh = '';
  int refreshes = 0;
  final requests = <String>[];

  /// Downloads are refused (the account may not download).
  bool forbidDownloads = false;

  /// A download is cut off after this many bytes (once), as if the
  /// connection dropped.
  int? dropAfter;
  final ranges = <String?>[];

  /// The account's place in each book: (seconds, last update ms).
  final places = <String, (double, int)>{};

  /// The bytes of a downloadable file.
  static List<int> fileBytes(String ino, int size) => List.generate(size, (i) => (i * 7 + ino.hashCode) & 0xFF);

  /// The next API request is refused, as if the access token ran out.
  void expireAccess() => access = 'expired-${_n++}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() => _server.close(force: true);

  void _issue() {
    access = 'access-${_n++}';
    refresh = 'refresh-${_n++}';
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    requests.add('${req.method} $path');
    final res = req.response;
    void json(Object body, [int status = 200]) {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(body));
    }

    final body = await utf8.decoder.bind(req).join();
    if (path == '/status') {
      json({'app': 'audiobookshelf', 'serverVersion': oldServer ? '2.17.0' : '2.37.2', 'isInit': true, 'authMethods': ssoOnly ? ['openid'] : ['local', 'openid']});
    } else if (path == '/login' && req.method == 'POST') {
      final creds = jsonDecode(body) as Map;
      if (creds['username'] != 'reader' || creds['password'] != 'secret') {
        res.statusCode = 401;
        res.write('Unauthorized');
      } else {
        _issue();
        final login = fixture('login');
        final user = Map<String, Object?>.of(login['user']! as Map<String, Object?>);
        if (oldServer) {
          user
            ..remove('accessToken')
            ..remove('refreshToken')
            ..['token'] = access;
        } else {
          user
            ..['accessToken'] = access
            ..['refreshToken'] = req.headers.value('x-return-tokens') == 'true' ? refresh : null
            ..['token'] = 'old-style';
        }
        json({...login, 'user': user});
      }
    } else if (path == '/auth/refresh' && req.method == 'POST') {
      // Slow enough that requests failing together overlap.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (req.headers.value('x-refresh-token') != refresh) {
        json({'error': 'Invalid refresh token'}, 401);
      } else {
        refreshes++;
        _issue();
        json({'user': {'id': 'u', 'accessToken': access, 'refreshToken': refresh}});
      }
    } else if (path == '/logout') {
      json({});
    } else if (req.headers.value('authorization') != 'Bearer $access') {
      res.statusCode = 401;
      res.write('Unauthorized');
    } else if (path == '/api/libraries') {
      json({
        'libraries': [
          ...(fixture('libraries')['libraries']! as List),
          {'id': 'pod', 'name': 'Podcasts', 'mediaType': 'podcast'},
        ],
      });
    } else if (RegExp(r'^/api/libraries/[^/]+/items$').hasMatch(path)) {
      final limit = int.parse(req.uri.queryParameters['limit']!);
      final page = int.parse(req.uri.queryParameters['page']!);
      final all = [for (var i = 0; i < bookCount; i++) _item(i)];
      json({'results': all.skip(page * limit).take(limit).toList(), 'total': bookCount, 'limit': limit, 'page': page});
    } else if (RegExp(r'^/api/items/[^/]+/cover$').hasMatch(path)) {
      final id = path.split('/')[3];
      if (id == 'book-0') {
        res.headers.contentType = ContentType('image', 'jpeg');
        res.add([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      } else {
        res.statusCode = 404;
      }
    } else if (RegExp(r'^/api/items/[^/]+/file/[^/]+/download$').hasMatch(path)) {
      if (forbidDownloads) {
        res.statusCode = 403;
      } else {
        final ino = path.split('/')[5];
        final f = ((fixture('item_expanded')['media']! as Map)['audioFiles']! as List).cast<Map>().firstWhere((f) => '${f['ino']}' == ino);
        final bytes = fileBytes(ino, (f['metadata'] as Map)['size'] as int);
        final range = req.headers.value('range');
        ranges.add(range);
        final from = range == null ? 0 : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        res.statusCode = range == null ? 200 : 206;
        var body = bytes.sublist(from);
        if (dropAfter case final n?) {
          // Says the whole file is coming, sends the first n bytes, hangs up.
          dropAfter = null;
          final socket = await res.detachSocket(writeHeaders: false);
          socket.add(latin1.encode('HTTP/1.1 ${range == null ? '200 OK' : '206 Partial Content'}\r\nContent-Length: ${body.length}\r\n\r\n'));
          socket.add(body.sublist(0, n));
          await socket.flush();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          socket.destroy();
          return;
        }
        res.contentLength = body.length;
        res.add(body);
      }
    } else if (RegExp(r'^/api/me/progress/[^/]+$').hasMatch(path)) {
      final id = path.split('/').last;
      if (req.method == 'PATCH') {
        final j = jsonDecode(body) as Map;
        places[id] = ((j['currentTime'] as num).toDouble(), DateTime.now().millisecondsSinceEpoch);
        json({});
      } else if (places[id] case (final t, final at)) {
        json({'currentTime': t, 'lastUpdate': at, 'isFinished': false});
      } else {
        res.statusCode = 404;
      }
    } else if (path.startsWith('/api/items/')) {
      json(fixture('item_expanded'));
    } else {
      res.statusCode = 404;
    }
    await res.close();
  }

  Map<String, Object?> _item(int i) => {
        'id': 'book-$i',
        'libraryId': 'lib',
        'addedAt': 1763500000000 + i,
        'updatedAt': 1763500000000 + i,
        'media': {
          'duration': 60.5 * (i + 1),
          'numTracks': 1,
          'coverPath': i == 0 ? '/covers/x.jpg' : null,
          'metadata': {'title': 'Book $i', 'authorName': 'Ada Tester', 'seriesName': i.isEven ? 'Keepers #${i + 1}' : ''},
        },
      };
}

void main() {
  group('server addresses', () {
    test('get a scheme, lose a trailing slash, and refuse what isn\'t an address', () {
      expect(normalizeServerAddress('192.168.1.20:13378')!.toString(), 'http://192.168.1.20:13378');
      expect(normalizeServerAddress('nas.local/abs/')!.toString(), 'http://nas.local/abs');
      expect(normalizeServerAddress('books.example.com')!.toString(), 'https://books.example.com');
      expect(normalizeServerAddress(' http://books.example.com:8080/ ')!.toString(), 'http://books.example.com:8080');
      expect(normalizeServerAddress(''), isNull);
      expect(normalizeServerAddress('ftp://x.com'), isNull);
    });

    test('home addresses are told apart from the internet', () {
      for (final h in ['localhost', '127.0.0.1', '10.0.0.5', '172.20.1.1', '192.168.1.20', 'nas.local', 'nas', '100.101.1.2', 'fd00::1', '[fe80::1]']) {
        expect(isLocalHost(h), isTrue, reason: h);
      }
      for (final h in ['books.example.com', '8.8.8.8', '172.32.0.1', '2001:db8::1']) {
        expect(isLocalHost(h), isFalse, reason: h);
      }
    });
  });

  group('books from the server', () {
    test('a listed book (minified) and a full one', () {
      final listed = fixture('items_page')['results']! as List;
      final books = [for (final j in listed) AbsBook.fromJson(j)!];
      final lamp = books.firstWhere((b) => b.title == 'The First Lamp');
      expect(lamp.author, 'Ada Tester');
      expect((lamp.series, lamp.seriesNumber), ('Lighthouse Keepers', '1'));
      expect(lamp.hasCover, isTrue);
      expect(lamp.duration.inMilliseconds, closeTo(6594, 1));

      final full = AbsBook.fromJson(fixture('item_expanded'))!;
      expect(full.title, 'Two Tides');
      expect((full.series, full.seriesNumber), ('Lighthouse Keepers', '2'));
      expect(full.fileCount, 3);
      expect(full.updatedAt.isAfter(DateTime.utc(2026)), isTrue);
    });

    test('survive a round trip through the cache format', () {
      final b = AbsBook.fromJson(fixture('item_expanded'))!;
      final again = AbsBook.fromJson(jsonDecode(jsonEncode(b.toJson())))!;
      expect([again.id, again.title, again.author, again.series, again.seriesNumber, again.fileCount, again.hasCover, again.updatedAt],
          [b.id, b.title, b.author, b.series, b.seriesNumber, b.fileCount, b.hasCover, b.updatedAt]);
      expect(again.duration.inMilliseconds, b.duration.inMilliseconds);
    });

    test('a play session streams from the session\'s public addresses, with chapters and the place', () {
      final s = AbsSession.fromJson(fixture('play_session'), Uri.parse('http://nas.local:13378'))!;
      expect(s.direct, isTrue);
      expect(s.tracks.map((u) => u.toString()), [
        for (var i = 1; i <= 3; i++) 'http://nas.local:13378/public/session/${s.id}/track/$i',
      ]);
      expect(s.trackDurations.map((d) => d.inMilliseconds), [3733, 3792, 3792]);
      expect(s.chapters.map((c) => c.$1), ['Part 01', 'Part 02', 'Part 03']);
      expect(s.chapters[1].$2.inMilliseconds, 3733);
      expect(AbsSession.fromJson(fixture('play_session'), Uri.parse('https://x.com/abs'))!.tracks.first.path, startsWith('/abs/public/session/'));
    });

    test('series names with and without numbers', () {
      expect(parseSeriesName('Lighthouse Keepers #2'), ('Lighthouse Keepers', '2'));
      expect(parseSeriesName('The Expanse #1.5'), ('The Expanse', '1.5'));
      expect(parseSeriesName('Discworld'), ('Discworld', ''));
    });
  });

  group('signing in', () {
    late FakeAbs fake;
    setUp(() async {
      fake = FakeAbs();
      await fake.start();
    });
    tearDown(() => fake.stop());

    test('gets both tokens and what the account may do', () async {
      final (server, tokens) = await AbsClient.signIn(fake.url, 'reader', 'secret');
      expect(server.url, fake.url);
      expect(server.username, 'reader');
      expect(server.serverVersion, '2.37.2');
      expect(server.canDownload, isFalse, reason: 'the fixture\'s account can\'t download');
      expect(tokens.access, fake.access);
      expect(tokens.refresh, fake.refresh);
    });

    test('says so for a wrong password, a wrong address, or a server with only single sign-on', () async {
      await expectLater(AbsClient.signIn(fake.url, 'reader', 'nope'), throwsA(isA<AbsAuthException>()));
      await expectLater(AbsClient.signIn('http://127.0.0.1:1', 'reader', 'secret', timeout: const Duration(seconds: 2)),
          throwsA(isA<AbsUnreachableException>()));
      final sso = FakeAbs(ssoOnly: true);
      await sso.start();
      await expectLater(
          AbsClient.signIn(sso.url, 'reader', 'secret'), throwsA(isA<AbsException>().having((e) => e.message, 'message', contains('single sign-on'))));
      await sso.stop();
    });

    test('a server before 2.26 gives one long-lived token', () async {
      final old = FakeAbs(oldServer: true);
      await old.start();
      final (server, tokens) = await AbsClient.signIn(old.url, 'reader', 'secret');
      expect(tokens.access, old.access);
      expect(tokens.refresh, isNull);
      expect(server.serverVersion, '2.37.2', reason: 'the login answer\'s own version wins');
      await old.stop();
    });
  });

  group('a signed-in client', () {
    late FakeAbs fake;
    late AbsClient client;
    late List<AbsTokens> saved;

    setUp(() async {
      fake = FakeAbs(bookCount: 5);
      await fake.start();
      final (server, tokens) = await AbsClient.signIn(fake.url, 'reader', 'secret');
      saved = [];
      client = AbsClient(server, tokens, onTokens: saved.add);
    });
    tearDown(() async {
      client.close();
      await fake.stop();
    });

    test('lists book libraries only, and every book a page at a time', () async {
      final libraries = await client.libraries();
      expect(libraries.map((l) => l.name), ['Audiobooks']);
      final books = await client.allBooks('lib', pageSize: 2);
      expect(books.map((b) => b.title), ['Book 0', 'Book 1', 'Book 2', 'Book 3', 'Book 4']);
      expect(fake.requests.where((r) => r.endsWith('/items')), hasLength(3));
      expect(books[2].series, 'Keepers');
      expect(books[2].seriesNumber, '3');
    });

    test('a cover, or null when the book has none', () async {
      expect(await client.cover('book-0'), [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      expect(await client.cover('book-1'), isNull);
    });

    test('when the access token runs out, refreshes once for requests failing together, and saves the new pair', () async {
      fake.expireAccess();
      final results = await Future.wait([client.libraries(), client.libraries(), client.allBooks('lib')]);
      expect(results, hasLength(3));
      expect(fake.refreshes, 1);
      expect(saved.single.access, fake.access);
      expect(saved.single.refresh, fake.refresh);
      expect(client.tokens.refresh, fake.refresh);
    });

    test('when the refresh token is refused too, asks to sign in again', () async {
      fake.expireAccess();
      fake.refresh = 'revoked';
      await expectLater(client.libraries(), throwsA(isA<AbsAuthException>()));
      expect(saved, isEmpty);
    });
  });

  test('the server list keeps servers without secrets, and the cache keeps shelves and covers', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final list = AbsServerList(prefs);
    const server = AbsServer(id: 's1', url: 'http://nas.local:13378', username: 'reader', userId: 'u', serverVersion: '2.37.2', canDownload: false);
    await list.save([server]);
    final loaded = AbsServerList(prefs).load().single;
    expect([loaded.id, loaded.url, loaded.username, loaded.canDownload, loaded.displayName], ['s1', 'http://nas.local:13378', 'reader', false, 'nas.local:13378']);
    expect(prefs.getString('abs_servers'), isNot(contains('token')));

    final tmp = await Directory.systemTemp.createTemp('abs_cache');
    addTearDown(() => tmp.delete(recursive: true));
    final cache = AbsCache(tmp);
    expect(await cache.books('s1', 'lib'), isNull);
    final books = [for (final j in fixture('items_page')['results']! as List) AbsBook.fromJson(j)!];
    await cache.saveBooks('s1', 'lib', books);
    expect((await cache.books('s1', 'lib'))!.map((b) => b.title), books.map((b) => b.title));
    await cache.saveLibraries('s1', const [AbsLibrary(id: 'lib', name: 'Audiobooks', mediaType: 'book')]);
    expect((await cache.libraries('s1'))!.single.name, 'Audiobooks');

    await cache.saveCover('s1', 'book', 1, Uint8List.fromList([1]));
    final newer = await cache.saveCover('s1', 'book', 2, Uint8List.fromList([2]));
    expect(newer.parent.listSync().map((e) => p.basename(e.path)), ['book-2.jpg'], reason: 'the old version is replaced');

    await cache.clear('s1');
    expect(await cache.books('s1', 'lib'), isNull);

    final vault = MemoryTokenVault();
    await vault.write('s1', const AbsTokens(access: 'a', refresh: 'r'));
    expect((await vault.read('s1'))!.refresh, 'r');
    expect(AbsTokens.fromJson(jsonDecode(jsonEncode(const AbsTokens(access: 'a').toJson())))!.refresh, isNull);
  });
}
