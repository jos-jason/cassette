// Sends a file through PocketBaseBackend, fetches it back and compares
// hashes, printing progress. With --stop-after N it stops the upload after
// N chunk requests first and carries on, as after a pause or a crash.
//
//   PB_EMAIL=.. PB_PASSWORD=.. dart run tool/pb_files_check.dart FILE [--server URL] [--stop-after N]
//
// Point --server at tool/flaky_proxy.dart to test a bad connection. The
// copy on the server is deleted at the end.

import 'dart:io';

import 'package:cassette/sync/engine/backend.dart';
import 'package:cassette/sync/pocketbase/pb_client.dart';
import 'package:cassette/sync/pocketbase/pocketbase_backend.dart';

Future<void> main(List<String> argv) async {
  final args = [...argv];
  String? option(String name) {
    final i = args.indexOf(name);
    if (i < 0 || i + 1 >= args.length) return null;
    final v = args[i + 1];
    args.removeRange(i, i + 2);
    return v;
  }

  final server = option('--server') ?? 'http://127.0.0.1:8090';
  final stopAfter = int.tryParse(option('--stop-after') ?? '');
  final email = Platform.environment['PB_EMAIL'], password = Platform.environment['PB_PASSWORD'];
  if (args.length != 1 || email == null || password == null) {
    stderr.writeln('usage: PB_EMAIL=.. PB_PASSWORD=.. dart run tool/pb_files_check.dart FILE [--server URL] [--stop-after N]');
    exit(64);
  }
  final file = File(args.single);
  final size = await file.length();
  final watch = Stopwatch()..start();
  String t() => '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(0)}s';

  final pb = PbClient(Uri.parse(server));
  await pb.signIn(email, password);
  final backend = PocketBaseBackend(pb);
  final hash = await hashOfFile(file);
  stderr.writeln('${t()} hashed ${size >> 20} MB: $hash');
  await backend.deleteFile(hash);

  Future<void> send({bool Function()? cancelled}) async {
    var sent = 0, lastShown = 0;
    await backend.uploadFile(hash, file, cancelled: cancelled, onBytes: (n) {
      sent += n;
      if (sent - lastShown >= 64 << 20) {
        lastShown = sent;
        stderr.writeln('${t()} sent ${sent >> 20} of ${size >> 20} MB');
      }
    });
  }

  if (stopAfter != null) {
    var calls = 0;
    try {
      await send(cancelled: () => ++calls > stopAfter);
    } on FileTransferCancelled {
      stderr.writeln('${t()} stopped after $stopAfter chunks; carrying on');
    }
  }
  await send();
  stderr.writeln('${t()} sent; on the server: ${await backend.hasFile(hash)}');

  final part = File('${file.path}.check.part');
  var got = 0, lastShown = 0;
  await backend.downloadFile(hash, part, onBytes: (n) {
    got += n;
    if (got - lastShown >= 64 << 20) {
      lastShown = got;
      stderr.writeln('${t()} fetched ${got >> 20} of ${size >> 20} MB');
    }
  });
  final back = await hashOfFile(part);
  await part.delete();
  await backend.deleteFile(hash);
  stderr.writeln('${t()} fetched; hash ${back == hash ? 'matches' : 'DIFFERS'}; deleted from the server');
  exit(back == hash ? 0 : 1);
}
