import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'pb_client.dart';

/// PocketBase's realtime stream (server-sent events), for one thing:
/// hearing that another device stored a change. The event says nothing
/// more than that; the normal sync then fetches it, so there is one way
/// changes get in.
///
/// The server lets a connection go after a few quiet minutes, and phones
/// drop them all the time, so this reconnects for as long as it's
/// listened to, waiting longer after each try that fails. Coming back
/// from a drop counts as an event: something may have been missed.
///
/// [newClient] makes the connection's own HTTP client, closed to hang up.
Stream<void> pbChanges(
  PbClient pb, {
  required String ownDevice,
  http.Client Function() newClient = http.Client.new,
  Duration firstDelay = const Duration(seconds: 1),
  Duration maxDelay = const Duration(minutes: 1),
  Duration quiet = const Duration(minutes: 6),
}) {
  late final StreamController<void> out;
  http.Client? client;
  StreamSubscription<String>? lines;
  Completer<void>? ended;
  Timer? wait;
  var stopped = false;

  void hangUp() {
    unawaited(lines?.cancel());
    lines = null;
    client?.close();
    client = null;
    if (ended case final e? when !e.isCompleted) e.complete();
  }

  /// One connection, until it ends. Returns whether it got as far as
  /// being subscribed.
  Future<bool> connect(bool again) async {
    var subscribed = false;
    final c = client = newClient();
    final done = ended = Completer<void>();
    try {
      final res = await c.send(http.Request('GET', pb.uri('/api/realtime'))).timeout(PbClient.requestTimeout);
      if (stopped || res.statusCode != 200) return false;
      var event = '';
      final data = StringBuffer();

      Future<void> dispatch() async {
        final name = event, text = data.toString();
        event = '';
        data.clear();
        if (name == 'PB_CONNECT') {
          final id = (jsonDecode(text) as Map)['clientId'] as String;
          await pb.jsonAny('POST', '/api/realtime', body: {'clientId': id, 'subscriptions': ['changes']});
          subscribed = true;
          if (again && !stopped) out.add(null);
        } else if (name == 'changes') {
          final record = (jsonDecode(text) as Map)['record'];
          if (!stopped && record is Map && record['device'] != ownDevice) out.add(null);
        }
      }

      lines = res.stream.timeout(quiet).transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) {
          if (line.isEmpty) {
            // Anything wrong with an event ends this connection.
            dispatch().catchError((Object _) => hangUp());
          } else if (line.startsWith('event:')) {
            event = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            data.write(line.substring(5).trim());
          }
        },
        onError: (Object _) => hangUp(),
        onDone: hangUp,
        cancelOnError: true,
      );
      await done.future;
    } catch (_) {
      // No network, no server, no sign-in yet: try again later.
    } finally {
      hangUp();
    }
    return subscribed;
  }

  Future<void> run() async {
    var delay = firstDelay;
    var missed = false;
    while (!stopped) {
      final lasted = Stopwatch()..start();
      final subscribed = await connect(missed);
      if (stopped) return;
      missed = true;
      // Start over only after a connection that held: one that's let go
      // at once, again and again, keeps backing off.
      if (subscribed && lasted.elapsed > firstDelay * 10) delay = firstDelay;
      final pause = Completer<void>();
      wait = Timer(delay, pause.complete);
      await pause.future;
      delay = delay * 2 > maxDelay ? maxDelay : delay * 2;
    }
  }

  out = StreamController<void>(
    onListen: () => unawaited(run()),
    onCancel: () {
      stopped = true;
      wait?.cancel();
      hangUp();
    },
  );
  return out.stream;
}
