import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/change.dart';
import 'package:cassette/sync/engine/hlc.dart';
import 'package:cassette/sync/pocketbase/pb_client.dart';
import 'package:cassette/sync/pocketbase/pocketbase_backend.dart';
import 'package:cassette/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'sync_harness.dart';

/// An in-memory stand-in for the part of PocketBase that sync uses,
/// following server/pb_migrations/1763000000_changes.js and
/// server/pb_hooks/cassette.pb.js: records are owner-only, write-once,
/// numbered in the order stored, unique on (owner, entity, entity_id,
/// hlc), and a batch is all or nothing. It can drop requests before they
/// arrive ([dropRate]) or lose the response after the server acted on
/// them ([lostRate]). The real server is checked by the tests at the
/// bottom, when CASSETTE_PB_* is set (see server/README.md).
class FakeChanges {
  FakeChanges({this.dropRate = 0, this.lostRate = 0, int seed = 1}) : _rng = Random(seed);

  final double dropRate;
  final double lostRate;
  final Random _rng;
  final records = <Map<String, dynamic>>[];
  var batchEnabled = true;
  var info = <String, dynamic>{'app': 'cassette', 'schema': supportedServerSchema};
  var requests = 0;

  /// Accounts that can sign in: email to (password, user ID).
  final accounts = <String, (String, String)>{};

  /// Tokens that no longer work.
  final revoked = <String>{};
  var tooManyTries = false;
  var _renewals = 0;

  PbClient client(String user, {String? token}) => PbClient(Uri.parse('http://pb.test'), client: httpClient)
    ..token = token ?? 'tok-$user'
    ..userId = user;

  late final http.Client httpClient = MockClient(_handle);

  Future<http.Response> _handle(http.Request r) async {
    requests++;
    if (_rng.nextDouble() < dropRate) throw http.ClientException('dropped before arriving');
    final res = _route(r);
    if (_rng.nextDouble() < lostRate) throw http.ClientException('response lost');
    return res;
  }

  http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  String? _user(http.Request r) {
    final t = r.headers['Authorization'];
    return t != null && t.startsWith('tok-') && !revoked.contains(t) ? t.substring(4).split('#').first : null;
  }

  /// null when it's fine, else the error body.
  Map<String, dynamic>? _check(String? user, Map<String, dynamic> body, List<Map<String, dynamic>> alsoNew) {
    if (user == null || body['owner'] != user || body.containsKey('seq')) return {'message': 'rule'};
    bool same(Map<String, dynamic> a) =>
        a['owner'] == body['owner'] && a['entity'] == body['entity'] && a['entity_id'] == body['entity_id'] && a['hlc'] == body['hlc'];
    if (records.any(same) || alsoNew.any(same)) {
      return {'data': {'hlc': {'code': 'validation_not_unique'}}};
    }
    return null;
  }

  Map<String, dynamic> _make(Map<String, dynamic> body) =>
      {...body, 'id': 'r${records.length + 1}', 'seq': records.length + 1};

  http.Response _route(http.Request r) {
    final path = r.url.path;
    if (r.method == 'GET' && path == '/api/cassette/info') return _json(info);
    final user = _user(r);
    if (path == '/api/collections/users/auth-with-password') {
      if (tooManyTries) return _json({'message': 'slow down'}, 429);
      final body = jsonDecode(r.body) as Map;
      final account = accounts[body['identity']];
      if (account == null || account.$1 != body['password']) return _json({'message': 'Failed to authenticate.'}, 400);
      return _json({'token': 'tok-${account.$2}', 'record': {'id': account.$2}});
    }
    if (path == '/api/collections/users/auth-refresh') {
      if (user == null) return _json({'message': 'The request requires valid record authorization token.'}, 401);
      return _json({'token': 'tok-$user#${++_renewals}', 'record': {'id': user}});
    }
    if (r.method == 'POST' && path == '/api/batch') {
      if (!batchEnabled) return _json({'message': 'batch disabled'}, 403);
      final reqs = ((jsonDecode(r.body) as Map)['requests'] as List).cast<Map<String, dynamic>>();
      final made = <Map<String, dynamic>>[];
      for (final q in reqs) {
        final body = Map<String, dynamic>.from(q['body'] as Map);
        final err = _check(user, body, made);
        if (err != null) return _json({'data': {'requests': {'${made.length}': {'code': 'batch_request_failed', 'response': err}}}}, 400);
        made.add({...body, 'id': 'r${records.length + made.length + 1}', 'seq': records.length + made.length + 1});
      }
      records.addAll(made);
      return _json([for (final m in made) {'status': 200, 'body': m}]);
    }
    if (r.method == 'POST' && path == '/api/collections/changes/records') {
      final body = Map<String, dynamic>.from(jsonDecode(r.body) as Map);
      final err = _check(user, body, const []);
      if (err != null) return _json(err, 400);
      final rec = _make(body);
      records.add(rec);
      return _json(rec);
    }
    if (r.method == 'GET' && path == '/api/collections/changes/records') {
      if (user == null) return _json({'items': <Object>[]});
      final q = r.url.queryParameters;
      final after = int.parse(RegExp(r'seq > (\d+)').firstMatch(q['filter']!)!.group(1)!);
      final limit = int.parse(q['perPage']!);
      final mine = records.where((x) => x['owner'] == user && (x['seq'] as int) > after).toList()..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
      return _json({'items': mine.take(limit).toList()});
    }
    return _json({'message': 'not found'}, 404);
  }
}

void main() {
  var time = DateTime.utc(2026, 11, 20, 9);
  Change change(String id, int n, {String device = 'phone'}) =>
      Change(entity: 'group', id: id, hlc: Hlc(1700000000000 + n, 0, device), fields: {'name': 'G$n'});
  PocketBaseBackend backend(FakeChanges s, String user, {int batchSize = 100}) =>
      PocketBaseBackend(s.client(user), batchSize: batchSize, retryDelay: Duration.zero);

  setUp(() => time = DateTime.utc(2026, 11, 20, 9));

  test('changes go to the server in batches, and come back in order, once', () async {
    final s = FakeChanges();
    final phone = backend(s, 'u1', batchSize: 4);
    await phone.push([for (var i = 0; i < 10; i++) change('g$i', i)]);
    expect(s.requests, 3, reason: 'ten changes, four to a request');

    final mac = backend(s, 'u1');
    final first = await mac.pull(null, limit: 6);
    expect(first.changes.map((c) => c.id), ['g0', 'g1', 'g2', 'g3', 'g4', 'g5']);
    expect(first.more, isTrue);
    final rest = await mac.pull(first.cursor, limit: 6);
    expect(rest.changes.map((c) => c.id), ['g6', 'g7', 'g8', 'g9']);
    expect(rest.more, isFalse);
    expect((await mac.pull(rest.cursor)).changes, isEmpty);

    await phone.push([change('g10', 10)]);
    final next = await mac.pull(rest.cursor);
    expect(next.changes.single.id, 'g10');
    expect(next.changes.single.hlc, Hlc(1700000000010, 0, 'phone'));
    expect(next.changes.single.fields, {'name': 'G10'});
    expect(next.changes.single.device, 'phone');
  });

  test('a change that can\'t be read is skipped, not fatal', () async {
    final s = FakeChanges();
    await backend(s, 'u1').push([change('ok1', 1)]);
    s.records.add({'id': 'x', 'seq': 2, 'owner': 'u1', 'device': 'd', 'entity': 'group', 'entity_id': 'bad', 'hlc': 'garbage', 'fields': {}});
    s.records.add({'id': 'y', 'seq': 3, 'owner': 'u1', 'device': 'd', 'entity': 'group', 'entity_id': 'bad2', 'hlc': '000000001700000000-00000-d', 'fields': 'nope'});
    await backend(s, 'u1').push([change('ok2', 2)]);
    final page = await backend(s, 'u1').pull(null);
    expect(page.changes.map((c) => c.id), ['ok1', 'ok2']);
    expect(page.cursor, '${s.records.last['seq']}');
  });

  test('each account sees only its own library', () async {
    final s = FakeChanges();
    await backend(s, 'u1').push([change('mine', 1)]);
    await backend(s, 'u2').push([change('theirs', 2)]);
    expect((await backend(s, 'u1').pull(null)).changes.single.id, 'mine');
    expect((await backend(s, 'u2').pull(null)).changes.single.id, 'theirs');
    expect(backend(s, 'u1').id, isNot(backend(s, 'u2').id));
  });

  test('a batch that was sent twice (a lost answer) is stored once', () async {
    final s = FakeChanges();
    final phone = backend(s, 'u1');
    final batch = [for (var i = 0; i < 5; i++) change('g$i', i)];
    await phone.push(batch);
    await phone.push(batch);
    await phone.push([...batch, change('new', 9)]);
    expect(s.records, hasLength(6));
  });

  test('without batches on the server, one at a time', () async {
    final s = FakeChanges()..batchEnabled = false;
    await backend(s, 'u1').push([for (var i = 0; i < 3; i++) change('g$i', i)]);
    expect(s.records, hasLength(3));
  });

  test('a refusal that isn\'t a duplicate is an error, and described', () async {
    final s = FakeChanges();
    final signedOut = PocketBaseBackend(s.client('u1', token: 'bad'), retryDelay: Duration.zero);
    await expectLater(signedOut.push([change('g', 1)]), throwsA(isA<PbException>()));
    expect(describeSyncError(PbException(401, '{}')), contains('Sign in again'));
    expect(describeSyncError(PbException(503, '{}')), contains('had a problem'));
    expect(describeSyncError(http.ClientException('x')), "Can't reach the sync server. Is it running, and is your VPN (such as Tailscale) switched on?");
  });

  test('knowing whether it\'s a Cassette server, and whether it\'s the right one', () async {
    final s = FakeChanges();
    expect(await checkCassetteServer(s.client('u1')), supportedServerSchema);
    s.info = {'app': 'cassette', 'schema': supportedServerSchema - 1};
    await expectLater(checkCassetteServer(s.client('u1')), throwsA(isA<ServerProblem>().having((e) => e.message, 'message', contains('needs updating'))));
    s.info = {'app': 'cassette', 'schema': supportedServerSchema + 1};
    await expectLater(checkCassetteServer(s.client('u1')), throwsA(isA<ServerProblem>().having((e) => e.message, 'message', contains('Update the app'))));
    s.info = {'app': 'something else'};
    await expectLater(checkCassetteServer(s.client('u1')), throwsA(isA<ServerProblem>()));
  });

  test('two devices through the server, over a flaky connection, end the same', () async {
    for (var seed = 0; seed < 5; seed++) {
      final s = FakeChanges(dropRate: 0.1, lostRate: 0.1, seed: seed);
      final phone = Device('phone', backend(s, 'u1'), now: () => time);
      final mac = Device('mac', backend(s, 'u1'), now: () => time, skew: const Duration(minutes: 4));
      Future<void> sync(Device d) async {
        for (var i = 0; i < 20; i++) {
          try {
            await d.sync();
            return;
          } on Object {
            // Try again, as the app does.
          }
        }
        fail('${d.name} never got through');
      }

      for (var i = 0; i < 12; i++) {
        time = time.add(const Duration(minutes: 1));
        final d = i.isEven ? phone : mac;
        await d.repo.saveGroup('g${i % 5}', 'Name $i by ${d.name}');
        if (i % 3 == 0) await sync(d);
      }
      for (var round = 0; round < 2; round++) {
        await sync(phone);
        await sync(mac);
      }
      expect(await mac.synced(), await phone.synced(), reason: 'seed $seed');
      expect((await phone.synced())['group'], hasLength(5));
      await phone.close();
      await mac.close();
    }
  });

  // The real server, when there is one:
  //   CASSETTE_PB_URL=http://127.0.0.1:8091 CASSETTE_PB_EMAIL=... CASSETTE_PB_PASSWORD=... tool/test.sh test/sync/pocketbase_backend_test.dart
  final env = Platform.environment;
  final url = env['CASSETTE_PB_URL'];
  final real = url != null && env['CASSETTE_PB_EMAIL'] != null && env['CASSETTE_PB_PASSWORD'] != null;

  group('against a real PocketBase', skip: real ? false : 'set CASSETTE_PB_URL, CASSETTE_PB_EMAIL and CASSETTE_PB_PASSWORD', () {
    Future<PocketBaseBackend> signedIn() async {
      final pb = PbClient(Uri.parse(url!));
      await checkCassetteServer(pb);
      await pb.signIn(env['CASSETTE_PB_EMAIL']!, env['CASSETTE_PB_PASSWORD']!);
      return PocketBaseBackend(pb);
    }

    test('two devices sync a library through it, and a repeat changes nothing', () async {
      final tag = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      final phone = Device('phone$tag', await signedIn(), now: DateTime.now);
      final mac = Device('mac$tag', await signedIn(), now: DateTime.now);
      await phone.repo.saveBook(book('b$tag'));
      await phone.repo.saveGroup('g$tag', 'Sci-fi');
      await phone.repo.addToGroup('g$tag', 'b$tag');
      for (var i = 0; i < 250; i++) {
        await phone.repo.saveBookmark(Bookmark(id: 'm$tag$i', bookId: 'b$tag', time: Duration(seconds: i), label: 'Mark $i'));
      }
      final report = await phone.sync();
      expect(report.sent, greaterThan(250));
      await mac.sync();
      await mac.repo.updateBook('b$tag', (b) => b.copyWith(author: 'F. Herbert'));
      await mac.sync();
      await phone.sync();
      expect(await mac.synced(), await phone.synced());
      expect((await phone.repo.getBook('b$tag'))!.author, 'F. Herbert');
      expect((await mac.repo.watchBookmarks('b$tag').first), hasLength(250));

      final again = await phone.sync();
      expect(again.sent, 0);
      expect(again.applied, 0);
      // The same changes sent again (as after a lost answer) are refused as
      // copies, not errors.
      final backend = await signedIn();
      await backend.push([Change(entity: 'group', id: 'g$tag', hlc: Hlc(1, 0, 'phone$tag'), fields: {'name': 'x'})]);
      await backend.push([Change(entity: 'group', id: 'g$tag', hlc: Hlc(1, 0, 'phone$tag'), fields: {'name': 'x'})]);
      await phone.close();
      await mac.close();
    });

    test('the server says what it is, and refuses a wrong password and self-registration', () async {
      final pb = PbClient(Uri.parse(url!));
      expect(await checkCassetteServer(pb), supportedServerSchema);
      await expectLater(pb.signIn(env['CASSETTE_PB_EMAIL']!, 'wrong-password'), throwsA(isA<PbException>()));
      await expectLater(
        pb.json('POST', '/api/collections/users/records', body: {'email': 'new${DateTime.now().millisecondsSinceEpoch}@example.com', 'password': 'Password-12345', 'passwordConfirm': 'Password-12345'}),
        throwsA(isA<PbException>().having((e) => e.status, 'status', 403)),
      );
    });
  });
}
