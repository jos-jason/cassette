// A TCP proxy that cuts connections at random, to test that uploads and
// downloads survive a bad network (spike S4).
//
//   dart run tool/flaky_proxy.dart --listen 8091 --upstream 8090 --drop 0.3
//
// Each connection is, with probability --drop, killed after a random
// number of bytes (up to --max-bytes in either direction), mid-request
// or mid-response. --seed makes runs repeatable.

import 'dart:io';
import 'dart:math';

Future<void> main(List<String> args) async {
  String opt(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final listen = int.parse(opt('--listen', '8091'));
  final upstream = int.parse(opt('--upstream', '8090'));
  final drop = double.parse(opt('--drop', '0.3'));
  final maxBytes = int.parse(opt('--max-bytes', '${16 << 20}'));
  final rng = Random(int.parse(opt('--seed', '1')));

  var connections = 0, dropped = 0;
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, listen);
  stderr.writeln('flaky proxy :$listen -> :$upstream, drop $drop');
  await for (final client in server) {
    connections++;
    final Socket up;
    try {
      up = await Socket.connect(InternetAddress.loopbackIPv4, upstream);
    } catch (_) {
      client.destroy();
      continue;
    }
    final cutAt = rng.nextDouble() < drop ? rng.nextInt(maxBytes) : -1;
    var moved = 0;
    var killed = false;
    void kill() {
      if (killed) return;
      killed = true;
      dropped++;
      stderr.writeln('dropped connection $connections after $moved bytes ($dropped dropped so far)');
      client.destroy();
      up.destroy();
    }

    void pipe(Socket from, Socket to) {
      from.listen((data) {
        moved += data.length;
        if (cutAt >= 0 && moved > cutAt) {
          kill();
          return;
        }
        to.add(data);
      }, onDone: () => to.destroy(), onError: (_) => to.destroy(), cancelOnError: true);
    }

    pipe(client, up);
    pipe(up, client);
  }
}
