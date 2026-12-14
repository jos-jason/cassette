import 'dart:async';
import 'dart:convert';

import 'package:cassette/sync/pocketbase/pb_client.dart';
import 'package:cassette/sync/pocketbase/pb_realtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The server's side of the realtime stream: each connection made, and
/// what was subscribed on it.
class FakeRealtime {
  final connections = <StreamController<List<int>>>[];
  final subscribed = <Map<String, Object?>>[];
  var refuse = false;

  late final client = MockClient.streaming((request, body) async {
    if (refuse) throw http.ClientException('no network');
    if (request.method == 'GET') {
      final stream = StreamController<List<int>>();
      connections.add(stream);
      return http.StreamedResponse(stream.stream, 200);
    }
    subscribed.add({
      'auth': request.headers['Authorization'],
      ...jsonDecode(await body.bytesToString()) as Map<String, Object?>,
    });
    return http.StreamedResponse(const Stream.empty(), 204);
  });

  void send(String text) => connections.last.add(utf8.encode(text));
  void hello() => send('id:c${connections.length}\nevent:PB_CONNECT\ndata:{"clientId":"c${connections.length}"}\n\n');
  String changeFrom(String device) => 'id:x\nevent:changes\ndata:{"action":"create","record":{"device":"$device"}}\n\n';
}

void main() {
  late FakeRealtime server;
  late PbClient pb;
  setUp(() {
    server = FakeRealtime();
    pb = PbClient(Uri.parse('http://server.test'), client: server.client)..token = 'token';
  });

  Stream<void> listen({Duration quiet = const Duration(seconds: 30)}) => pbChanges(
    pb,
    ownDevice: 'phone',
    newClient: () => server.client,
    firstDelay: const Duration(milliseconds: 10),
    maxDelay: const Duration(milliseconds: 80),
    quiet: quiet,
  );

  Future<void> wait([int ms = 20]) => Future<void>.delayed(Duration(milliseconds: ms));

  test('subscribes to changes, and speaks up for other devices only', () async {
    var events = 0;
    final sub = listen().listen((_) => events++);
    await wait();
    server.hello();
    await wait();
    expect(server.subscribed, [
      {'auth': 'token', 'clientId': 'c1', 'subscriptions': ['changes']},
    ]);
    expect(events, 0, reason: 'the first connection is nothing new');

    server.send(server.changeFrom('phone'));
    await wait();
    expect(events, 0);

    // Split across packets, with a keep-alive comment between.
    final text = ': ping\n\n${server.changeFrom('mac')}';
    for (var i = 0; i < text.length; i += 7) {
      server.send(text.substring(i, i + 7 > text.length ? text.length : i + 7));
    }
    await wait();
    expect(events, 1);
    await sub.cancel();
  });

  test('reconnects when let go, and counts that as something to fetch', () async {
    var events = 0;
    final sub = listen().listen((_) => events++);
    await wait();
    server.hello();
    await wait();

    unawaited(server.connections.last.close());
    await wait(80);
    expect(server.connections, hasLength(2));
    server.hello();
    await wait();
    expect(server.subscribed.last['clientId'], 'c2');
    expect(events, 1);
    await sub.cancel();
  });

  test('a connection that has gone silent is replaced', () async {
    final sub = listen(quiet: const Duration(milliseconds: 50)).listen((_) {});
    await wait(200);
    expect(server.connections.length, greaterThanOrEqualTo(2));
    await sub.cancel();
  });

  test('keeps trying when there is no network, and stops for good when cancelled', () async {
    server.refuse = true;
    final sub = listen().listen((_) {});
    await wait(300);
    expect(server.connections, isEmpty);
    server.refuse = false;
    await wait(150);
    expect(server.connections, hasLength(1));
    await sub.cancel();
    await wait(200);
    expect(server.connections, hasLength(1));
  });
}
