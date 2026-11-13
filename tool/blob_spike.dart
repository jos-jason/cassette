// Command-line driver for the chunked upload spike (S4).
//
//   PB_EMAIL=... PB_PASSWORD=... dart run tool/blob_spike.dart upload FILE
//   PB_EMAIL=... PB_PASSWORD=... dart run tool/blob_spike.dart download SHA256 OUT
//
// Options:
//   --server URL       PocketBase address (default http://127.0.0.1:8090)
//   --parallel N       chunks in flight (default 3)
//   --crash-after N    exit abruptly after N chunks this run, with other
//                      chunks still mid-request, as if the app were killed
//
// Prints progress to stderr and a JSON result line to stdout.

import 'dart:convert';
import 'dart:io';

import 'package:cassette/sync/pocketbase/blob_transfer.dart';
import 'package:cassette/sync/pocketbase/pb_client.dart';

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
  final parallel = int.parse(option('--parallel') ?? '3');
  final crashAfter = int.tryParse(option('--crash-after') ?? '');
  final email = Platform.environment['PB_EMAIL'], password = Platform.environment['PB_PASSWORD'];
  if (args.isEmpty || email == null || password == null) {
    stderr.writeln('usage: PB_EMAIL=.. PB_PASSWORD=.. dart run tool/blob_spike.dart upload FILE | download SHA OUT');
    exit(64);
  }

  final pb = PbClient(Uri.parse(server));
  await pb.signIn(email, password);
  final transfer = BlobTransfer(pb, parallel: parallel);

  var updates = 0, lastTenth = -1;
  void progress(TransferProgress p) {
    if (crashAfter != null && updates++ > crashAfter) {
      stderr.writeln('simulated crash');
      exit(3);
    }
    final tenth = (p.fraction * 10).floor();
    if (tenth != lastTenth) {
      lastTenth = tenth;
      stderr.writeln('${(p.fraction * 100).round()}%  ${p.doneBytes ~/ (1 << 20)} / ${p.totalBytes ~/ (1 << 20)} MB');
    }
  }

  final Map<String, Object> result;
  switch (args.first) {
    case 'upload':
      result = (await transfer.upload(File(args[1]), onProgress: progress)).toJson();
    case 'download':
      result = (await transfer.download(args[1], File(args[2]), onProgress: progress)).toJson();
    default:
      stderr.writeln('unknown command ${args.first}');
      exit(64);
  }
  stdout.writeln(jsonEncode(result));
  pb.close();
}
