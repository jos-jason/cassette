import 'dart:convert';
import 'dart:io';

import '../engine/backend.dart';
import '../engine/change.dart';
import 'blob_transfer.dart';
import 'pb_client.dart';
import 'pb_realtime.dart';

/// The version of the server's schema this app speaks (`schema` in
/// `server/pb_hooks/cassette.pb.js`).
const supportedServerSchema = 1;

/// The server answered, but it isn't one this app can sync with.
class ServerProblem implements Exception {
  const ServerProblem(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Asks the server what it is. Throws [ServerProblem] when it isn't a
/// Cassette server, or its schema is older or newer than this app's.
Future<int> checkCassetteServer(PbClient pb) async {
  final Map<String, dynamic> info;
  try {
    info = await pb.json('GET', '/api/cassette/info');
  } on PbException catch (e) {
    if (e.status == 404) {
      throw const ServerProblem('That server doesn\'t look like a Cassette server. Is the address right, and is the server set up with Cassette\'s files?');
    }
    rethrow;
  } on FormatException {
    throw const ServerProblem('That address answered, but not as a Cassette server.');
  }
  if (info['app'] != 'cassette' || info['schema'] is! int) {
    throw const ServerProblem('That address answered, but not as a Cassette server.');
  }
  final schema = info['schema'] as int;
  if (schema < supportedServerSchema) {
    throw const ServerProblem('The server needs updating: it\'s older than this version of Cassette expects. Update its Cassette files (see the server guide).');
  }
  if (schema > supportedServerSchema) {
    throw const ServerProblem('The server is newer than this version of Cassette. Update the app.');
  }
  return schema;
}

/// Sync through a PocketBase server (plan §3, Backend A). Every change is
/// a record in the `changes` collection (`server/pb_migrations/
/// 1763000000_changes.js`); the server numbers them in the order it
/// stored them (`seq`), and the cursor is the last number seen.
///
/// A change that's sent twice (a response was lost, then it was retried)
/// is stored once: the server refuses the copy, which is fine. The
/// engine merges the same change idempotently, so nothing here needs to
/// worry about seeing one twice either.
class PocketBaseBackend implements SyncBackend, LiveChanges {
  PocketBaseBackend(this.pb, {this.batchSize = 100, this.retryDelay = const Duration(milliseconds: 500), BlobTransfer? blobs})
      : blobs = blobs ?? BlobTransfer(pb);

  /// Signed in.
  final PbClient pb;

  /// Changes per request. The server allows 200 in a batch.
  final int batchSize;

  /// Wait before the first retry of a request that hit a network error.
  final Duration retryDelay;

  /// Audio and pictures, in 8 MB pieces that can be resumed.
  final BlobTransfer blobs;

  @override
  String get id => 'pb:${pb.base.toString().replaceAll(RegExp(r'/$'), '')}:${pb.userId}';

  static const _records = '/api/collections/changes/records';

  Map<String, Object?> _body(Change c) => {
        'owner': pb.userId,
        'device': c.device,
        'entity': c.entity,
        'entity_id': c.id,
        'hlc': c.hlc.toString(),
        'fields': c.fields,
      };

  @override
  Future<void> push(List<Change> changes) async {
    for (var i = 0; i < changes.length; i += batchSize) {
      final part = changes.sublist(i, i + batchSize > changes.length ? changes.length : i + batchSize);
      await _pushBatch(part);
    }
  }

  Future<void> _pushBatch(List<Change> part) async {
    try {
      await withRetry(firstDelay: retryDelay, () => pb.jsonAny('POST', '/api/batch', body: {
            'requests': [for (final c in part) {'method': 'POST', 'url': _records, 'body': _body(c)}],
          }));
    } on PbException catch (e) {
      // The whole batch is refused when one change in it is (one that's
      // there already, from a try whose answer was lost) or when batches
      // are off: send them one at a time instead.
      if (e.status != 400 && e.status != 403 && e.status != 404) rethrow;
      for (final c in part) {
        try {
          await withRetry(firstDelay: retryDelay, () => pb.json('POST', _records, body: _body(c)));
        } on PbException catch (e) {
          if (!e.isNotUnique) rethrow;
        }
      }
    }
  }

  @override
  Future<PullPage> pull(String? cursor, {int limit = 500}) async {
    final after = cursor == null ? 0 : int.parse(cursor);
    final r = await withRetry(firstDelay: retryDelay, () => pb.json('GET', _records, query: {
          'filter': 'seq > $after',
          'sort': 'seq',
          'perPage': '$limit',
          'skipTotal': '1',
        }));
    final items = (r['items'] as List).cast<Map<String, dynamic>>();
    final changes = <Change>[];
    var last = after;
    for (final item in items) {
      final seq = (item['seq'] as num).toInt();
      if (seq > last) last = seq;
      final fields = item['fields'];
      try {
        changes.add(Change.fromJson({
          'entity': item['entity'],
          'id': item['entity_id'],
          'hlc': item['hlc'],
          'fields': fields is Map ? fields : (fields is String && fields.isNotEmpty ? jsonDecode(fields) : const <String, Object?>{}),
        }));
      } on Object catch (e) {
        // A change that can't be read (from some other program, or a newer
        // Cassette): skip it rather than stop syncing for good.
        if (e is! FormatException && e is! TypeError) rethrow;
      }
    }
    return PullPage(changes, '$last', more: items.length >= limit);
  }

  @override
  Stream<void> remoteChanged(String ownDevice) => pbChanges(pb, ownDevice: ownDevice);

  // MARK: Files

  @override
  Future<bool> hasFile(String sha256) => blobs.has(sha256);

  @override
  Future<void> uploadFile(String sha256, File file, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    var reported = 0;
    await blobs.upload(file, sha256: sha256, cancelled: cancelled, onProgress: (p) {
      // Running totals in, increments out (the same as the folder's).
      if (p.doneBytes > reported) onBytes?.call(p.doneBytes - reported);
      reported = p.doneBytes;
    });
  }

  @override
  Future<void> downloadFile(String sha256, File part, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    var reported = 0;
    try {
      await blobs.downloadTo(sha256, part, cancelled: cancelled, onProgress: (p) {
        if (p.doneBytes > reported) onBytes?.call(p.doneBytes - reported);
        reported = p.doneBytes;
      });
    } on StateError {
      // Not on the server (yet), missing chunks, or not matching its
      // hash: not all there. The caller says so in plain words.
      throw SyncFileMissing(sha256);
    }
  }

  @override
  Future<List<StoredFile>> listFiles() async => [for (final b in await blobs.listComplete()) StoredFile(b.sha256, b.size, b.modified)];

  @override
  Future<void> deleteFile(String sha256) => blobs.remove(sha256);
}
