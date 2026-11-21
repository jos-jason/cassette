import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cassette/sync/pocketbase/blob_transfer.dart';
import 'package:cassette/sync/pocketbase/pb_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// An in-memory stand-in for the slice of PocketBase that blob transfer
/// uses, following the rules in server/pb_migrations/*_blobs.js. It can
/// drop requests before they arrive ([dropRate]) or lose responses after
/// the server acted on them ([lostRate]). The real server is exercised
/// by tool/blob_spike.dart (see the S4 notes in the plan).
class FakePocketBase {
  FakePocketBase({this.dropRate = 0, this.lostRate = 0, int seed = 1}) : _rng = Random(seed);

  final double dropRate;
  final double lostRate;
  final Random _rng;
  final blobs = <String, Map<String, dynamic>>{};
  final chunks = <String, Map<String, dynamic>>{};
  final files = <String, Uint8List>{};
  var _ids = 0;

  /// What the server says a blob's `updated` is, once completed.
  String completedAt = '2026-11-20 10:00:00.000Z';

  /// Called before each chunk is stored, to change the server mid-upload.
  void Function(int idx)? beforeChunk;

  PbClient client() => PbClient(Uri.parse('http://pb.test'), client: MockClient(_handle))
    ..token = 't'
    ..userId = 'u1';

  Future<http.Response> _handle(http.Request r) async {
    if (_rng.nextDouble() < dropRate) throw http.ClientException('dropped before arriving');
    final res = _route(r);
    if (_rng.nextDouble() < lostRate) throw http.ClientException('response lost');
    return res;
  }

  http.Response _route(http.Request r) {
    final path = r.url.path, q = r.url.queryParameters;
    String filterValue() => RegExp(r'"(.*)"').firstMatch(q['filter']!)!.group(1)!;

    if (r.method == 'GET' && path == '/api/collections/blobs/records') {
      if (q['filter'] == 'complete=true') {
        final done = blobs.values.where((b) => b['complete'] == true).toList();
        final per = int.parse(q['perPage']!), page = int.parse(q['page']!);
        return _json({'items': done.skip((page - 1) * per).take(per).toList()});
      }
      return _json({'items': blobs.values.where((b) => b['sha256'] == filterValue()).toList()});
    }
    if (r.method == 'DELETE' && path.startsWith('/api/collections/blobs/records/')) {
      final id = path.split('/').last;
      blobs.remove(id);
      for (final c in chunks.values.where((c) => c['blob'] == id).toList()) {
        chunks.remove(c['id']);
        files.remove(c['id']);
      }
      return http.Response('', 204);
    }
    if (r.method == 'POST' && path == '/api/collections/blobs/records') {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      if (blobs.values.any((b) => b['sha256'] == body['sha256'])) return _notUnique();
      final id = 'b${_ids++}';
      return _json(blobs[id] = {...body, 'id': id, 'updated': completedAt});
    }
    if (r.method == 'PATCH' && path.startsWith('/api/collections/blobs/records/')) {
      final b = blobs[path.split('/').last]!..addAll(jsonDecode(r.body) as Map<String, dynamic>);
      b['updated'] = completedAt;
      return _json(b);
    }
    if (r.method == 'GET' && path == '/api/collections/blob_chunks/records') {
      final all = chunks.values.where((c) => c['blob'] == filterValue()).toList()
        ..sort((a, b) => (a['idx'] as int).compareTo(b['idx'] as int));
      final per = int.parse(q['perPage']!), page = int.parse(q['page']!);
      return _json({'items': all.skip((page - 1) * per).take(per).toList()});
    }
    if (r.method == 'POST' && path == '/api/collections/blob_chunks/records') {
      final parts = _multipart(r);
      final blob = utf8.decode(parts['blob']!), idx = int.parse(utf8.decode(parts['idx']!));
      beforeChunk?.call(idx);
      if (blobs[blob]?['complete'] == true) return http.Response('{"message":"Failed to create record."}', 400);
      if (chunks.values.any((c) => c['blob'] == blob && c['idx'] == idx)) return _notUnique();
      final id = 'c${_ids++}', file = 'c${idx}_rand.bin';
      files[id] = Uint8List.fromList(parts['data']!);
      return _json(chunks[id] = {'id': id, 'blob': blob, 'idx': idx, 'sha256': utf8.decode(parts['sha256']!), 'data': file});
    }
    if (r.method == 'POST' && path == '/api/files/token') return _json({'token': 'ft'});
    if (r.method == 'GET' && path.startsWith('/api/files/blob_chunks/')) {
      if (q['token'] != 'ft') return http.Response('', 404);
      return http.Response.bytes(files[path.split('/')[4]]!, 200);
    }
    return http.Response('no route ${r.method} $path', 404);
  }

  http.Response _json(Object body) => http.Response(jsonEncode(body), 200);
  http.Response _notUnique() =>
      http.Response('{"data":{"idx":{"code":"validation_not_unique"}},"message":"Failed to create record."}', 400);

  /// Splits the multipart body that `http.MultipartRequest` sends.
  static Map<String, List<int>> _multipart(http.Request r) {
    final boundary = RegExp(r'boundary=(.+)$').firstMatch(r.headers['content-type']!)!.group(1)!;
    final body = r.bodyBytes, delim = latin1.encode('\r\n--$boundary');
    // Prefixing CRLF makes every delimiter look the same, including the first.
    final data = Uint8List.fromList([13, 10, ...body]);
    final starts = <int>[];
    for (var i = 0; i + delim.length <= data.length; i++) {
      var match = true;
      for (var j = 0; j < delim.length && match; j++) {
        match = data[i + j] == delim[j];
      }
      if (match) starts.add(i);
    }
    final out = <String, List<int>>{};
    for (var k = 0; k + 1 < starts.length; k++) {
      final part = data.sublist(starts[k] + delim.length + 2, starts[k + 1]);
      final split = latin1.decode(part).indexOf('\r\n\r\n');
      final name = RegExp(r'name="([^"]+)"').firstMatch(latin1.decode(part.sublist(0, split)))!.group(1)!;
      out[name] = part.sublist(split + 4);
    }
    return out;
  }
}

void main() {
  late Directory dir;
  late File source;
  late Uint8List bytes;
  const chunk = 1000;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('blob_test');
    bytes = Uint8List.fromList(List.generate(10500, (i) => (i * 31 + i ~/ 7) & 0xFF)); // 11 chunks, last partial
    source = File('${dir.path}/book.m4b')..writeAsBytesSync(bytes);
  });
  tearDown(() => dir.delete(recursive: true));

  BlobTransfer transfer(FakePocketBase pb, {int parallel = 3, int attempts = 8}) =>
      BlobTransfer(pb.client(), chunkSize: chunk, parallel: parallel, attempts: attempts, retryDelay: Duration.zero);

  test('round trip, then a second upload is skipped', () async {
    final pb = FakePocketBase();
    final up = await transfer(pb).upload(source);
    expect((up.chunksSent, up.alreadyComplete), (11, false));
    expect(pb.blobs.values.single['complete'], true);

    final again = await transfer(pb).upload(source);
    expect(again.alreadyComplete, isTrue);

    final out = File('${dir.path}/out.m4b');
    await transfer(pb).download(up.sha256, out);
    expect(out.readAsBytesSync(), bytes);
    expect(File('${out.path}.part').existsSync(), isFalse);
  });

  test('survives dropped requests and lost responses', () async {
    final pb = FakePocketBase(dropRate: 0.25, lostRate: 0.25, seed: 3);
    final up = await transfer(pb).upload(source);
    expect(up.retries, greaterThan(0));
    expect(pb.chunks.length, 11, reason: 'retries after a lost response must not store a chunk twice');
    expect(pb.blobs.length, 1);

    final out = File('${dir.path}/out.m4b');
    final down = await transfer(pb).download(up.sha256, out);
    expect(down.retries, greaterThan(0));
    expect(out.readAsBytesSync(), bytes);
  });

  test('an interrupted upload resumes where it stopped', () async {
    final pb = FakePocketBase();
    var calls = 0;
    await expectLater(
      transfer(pb, parallel: 1).upload(source, onProgress: (_) {
        if (++calls > 5) throw StateError('app killed');
      }),
      throwsStateError,
    );
    expect(pb.chunks.length, 5);
    expect(pb.blobs.values.single['complete'], false);

    final resumed = await transfer(pb).upload(source);
    expect((resumed.chunksSkipped, resumed.chunksSent), (5, 6));
    expect(pb.blobs.values.single['complete'], true);
  });

  test('an interrupted download resumes from the last whole chunk', () async {
    final pb = FakePocketBase();
    final up = await transfer(pb).upload(source);
    final out = File('${dir.path}/out.m4b');
    File('${out.path}.part').writeAsBytesSync(bytes.sublist(0, 3500)); // 3.5 chunks
    final down = await transfer(pb).download(up.sha256, out);
    expect(down.chunksResumed, 3);
    expect(out.readAsBytesSync(), bytes);
  });

  test('a corrupted chunk on the server is never written to disk', () async {
    final pb = FakePocketBase();
    final up = await transfer(pb).upload(source);
    pb.files.values.elementAt(4)[10] ^= 0xFF;
    final out = File('${dir.path}/out.m4b');
    await expectLater(transfer(pb, attempts: 2).download(up.sha256, out), throwsA(isA<SocketException>()));
    expect(out.existsSync(), isFalse);
  });

  test('stops early when another device finishes the same file first', () async {
    final pb = FakePocketBase();
    pb.beforeChunk = (idx) {
      if (idx == 6) pb.blobs.values.single['complete'] = true;
    };
    final up = await transfer(pb, parallel: 1).upload(source);
    expect(up.alreadyComplete, isTrue);
    expect(up.chunksSent, 6);
  });
}
