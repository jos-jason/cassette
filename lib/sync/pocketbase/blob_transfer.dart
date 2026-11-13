import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'pb_client.dart';

/// Resumable upload and download of large files (audiobooks) to stock
/// PocketBase, by splitting them into fixed-size chunks (spike S4).
///
/// A `blobs` record describes the whole file (owner, SHA-256, size,
/// chunk size and count, complete flag). Each chunk is a `blob_chunks`
/// record with one file, unique on (blob, idx). Because a record is
/// created atomically, a chunk is either fully on the server or absent:
/// resuming is just listing what's there and sending the rest. See
/// `server/pb_migrations/1762900000_blobs.js`.
class BlobTransfer {
  BlobTransfer(this.pb,
      {this.chunkSize = defaultChunkSize,
      this.parallel = 3,
      this.attempts = 8,
      this.retryDelay = const Duration(milliseconds: 500)});

  static const defaultChunkSize = 8 * 1024 * 1024;

  final PbClient pb;
  final int chunkSize;

  /// Chunks in flight at once.
  final int parallel;

  /// Tries per request before giving up.
  final int attempts;

  /// Wait before the first retry; doubles on each later one.
  final Duration retryDelay;

  Future<T> _retry<T>(Future<T> Function() action, void Function(Object) onRetry) =>
      withRetry(action, attempts: attempts, firstDelay: retryDelay, onRetry: onRetry);

  // MARK: Upload

  /// Uploads [file], skipping any chunks already on the server. Safe to
  /// call again after a crash, a lost connection, or on a file the
  /// server already has (it returns at once). [sha256] can be passed if
  /// already known, to save hashing the file again.
  Future<UploadResult> upload(File file, {String? sha256, void Function(TransferProgress)? onProgress}) async {
    final watch = Stopwatch()..start();
    final size = await file.length();
    final hash = sha256 ?? await sha256OfFile(file);
    final hashMs = watch.elapsedMilliseconds;
    final count = (size + chunkSize - 1) ~/ chunkSize;
    var retries = 0;
    void retried(Object _) => retries++;

    var blob = await _findBlob(hash, retried);
    if (blob != null && blob.complete) {
      return UploadResult(hash, size, alreadyComplete: true, hashMs: hashMs, totalMs: watch.elapsedMilliseconds);
    }
    if (blob != null && (blob.size != size || blob.chunkSize != chunkSize)) {
      throw StateError('Server has blob $hash with a different size or chunk size');
    }
    blob ??= await _createBlob(hash, size, count, retried);

    final present = {for (final c in await _listChunks(blob.id, retried)) c.idx};
    final missing = [for (var i = 0; i < count; i++) if (!present.contains(i)) i];
    var doneBytes = present.fold<int>(0, (sum, i) => sum + _chunkLength(i, size));
    onProgress?.call(TransferProgress(doneBytes, size));

    var sent = 0;
    var finishedElsewhere = false;
    final queue = missing.iterator;
    Future<void> worker() async {
      final raf = await file.open();
      try {
        while (true) {
          // Single-threaded event loop: no lock needed between workers.
          if (!queue.moveNext()) return;
          final idx = queue.current;
          await raf.setPosition(idx * chunkSize);
          final bytes = await raf.read(_chunkLength(idx, size));
          final chunkHash = sha256Of(bytes);
          await _retry(() async {
            try {
              await pb.multipart('/api/collections/blob_chunks/records',
                  fields: {'blob': blob!.id, 'idx': '$idx', 'sha256': chunkHash},
                  fileField: 'data',
                  filename: 'c$idx.bin',
                  bytes: bytes);
            } on PbException catch (e) {
              // An earlier attempt reached the server but its response
              // was lost, or another device sent the same chunk first.
              if (e.isNotUnique) return;
              // Chunks are refused once the blob is complete: another
              // device uploading the same file finished first.
              if (e.status == 400 && (await _findBlob(hash, retried))?.complete == true) {
                finishedElsewhere = true;
                return;
              }
              rethrow;
            }
          }, retried);
          if (finishedElsewhere) return;
          sent++;
          doneBytes += bytes.length;
          onProgress?.call(TransferProgress(doneBytes, size));
        }
      } finally {
        await raf.close();
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
    if (finishedElsewhere) {
      return UploadResult(hash, size,
          alreadyComplete: true, chunksSent: sent, chunksSkipped: present.length, retries: retries,
          hashMs: hashMs, totalMs: watch.elapsedMilliseconds);
    }

    final onServer = await _listChunks(blob.id, retried);
    if (onServer.length != count) {
      throw StateError('Expected $count chunks on the server, found ${onServer.length}');
    }
    await _retry(() => pb.json('PATCH', '/api/collections/blobs/records/${blob!.id}', body: {'complete': true}), retried);

    return UploadResult(hash, size,
        chunksSent: sent, chunksSkipped: present.length, retries: retries, hashMs: hashMs, totalMs: watch.elapsedMilliseconds);
  }

  // MARK: Download

  /// Downloads blob [sha256] to [dest]. Bytes go to `dest.part` first,
  /// so an interrupted download resumes from the last whole chunk; each
  /// chunk and then the whole file are checked against their SHA-256
  /// before `dest.part` is renamed to [dest].
  Future<DownloadResult> download(String sha256, File dest, {void Function(TransferProgress)? onProgress}) async {
    final watch = Stopwatch()..start();
    var retries = 0;
    void retried(Object _) => retries++;

    final blob = await _findBlob(sha256, retried);
    if (blob == null || !blob.complete) throw StateError('Blob $sha256 is not on the server');
    final chunks = await _listChunks(blob.id, retried);
    if (chunks.length != blob.chunkCount) throw StateError('Blob $sha256 is missing chunks');
    chunks.sort((a, b) => a.idx.compareTo(b.idx));

    final part = File('${dest.path}.part');
    final have = await part.exists() ? await part.length() : 0;
    final start = have ~/ blob.chunkSize;
    final raf = await part.open(mode: FileMode.append);
    try {
      await raf.truncate(start * blob.chunkSize);
      await raf.setPosition(start * blob.chunkSize);
      var doneBytes = start * blob.chunkSize;
      onProgress?.call(TransferProgress(doneBytes, blob.size));

      final token = _FileToken(pb);
      // Fetch [parallel] chunks at a time, write them in order.
      for (var i = start; i < chunks.length; i += parallel) {
        final batch = chunks.sublist(i, (i + parallel).clamp(0, chunks.length));
        final datas = await Future.wait(batch.map((c) => _retry(() async {
              final bytes = await pb.bytes('/api/files/blob_chunks/${c.id}/${c.file}',
                  query: {'token': await token.get(refresh: false)}).catchError((Object e) async {
                // Token expired (they last a few minutes): get a new one.
                if (e is PbException && (e.status == 403 || e.status == 404)) {
                  return pb.bytes('/api/files/blob_chunks/${c.id}/${c.file}', query: {'token': await token.get(refresh: true)});
                }
                throw e;
              });
              if (sha256Of(bytes) != c.sha256) throw const SocketException('Chunk checksum mismatch');
              return bytes;
            }, retried)));
        for (final d in datas) {
          await raf.writeFrom(d);
          doneBytes += d.length;
        }
        onProgress?.call(TransferProgress(doneBytes, blob.size));
      }
    } finally {
      await raf.close();
    }

    if (await part.length() != blob.size || await sha256OfFile(part) != sha256) {
      await part.delete();
      throw StateError('Downloaded file does not match $sha256');
    }
    await part.rename(dest.path);
    return DownloadResult(sha256, blob.size, chunksResumed: start, retries: retries, totalMs: watch.elapsedMilliseconds);
  }

  // MARK: Records

  Future<_Blob?> _findBlob(String sha256, void Function(Object) retried) async {
    final r = await _retry(
        () => pb.json('GET', '/api/collections/blobs/records', query: {'filter': 'sha256="$sha256"', 'perPage': '1', 'skipTotal': '1'}), retried);
    final items = r['items'] as List;
    return items.isEmpty ? null : _Blob.fromJson(items.first as Map<String, dynamic>);
  }

  Future<_Blob> _createBlob(String sha256, int size, int count, void Function(Object) retried) async {
    try {
      final r = await _retry(
          () => pb.json('POST', '/api/collections/blobs/records', body: {
                'owner': pb.userId,
                'sha256': sha256,
                'size': size,
                'chunk_size': chunkSize,
                'chunk_count': count,
                'complete': false,
              }), retried);
      return _Blob.fromJson(r);
    } on PbException catch (e) {
      // Created by an attempt whose response was lost, or by another
      // device uploading the same file at the same time.
      if (!e.isNotUnique) rethrow;
      return (await _findBlob(sha256, retried))!;
    }
  }

  Future<List<_Chunk>> _listChunks(String blobId, void Function(Object) retried) async {
    final out = <_Chunk>[];
    for (var page = 1;; page++) {
      final r = await _retry(
          () => pb.json('GET', '/api/collections/blob_chunks/records', query: {
                'filter': 'blob="$blobId"',
                'fields': 'id,idx,sha256,data',
                'sort': 'idx',
                'perPage': '500',
                'page': '$page',
                'skipTotal': '1',
              }), retried);
      final items = (r['items'] as List).cast<Map<String, dynamic>>();
      out.addAll(items.map(_Chunk.fromJson));
      if (items.length < 500) return out;
    }
  }

  int _chunkLength(int idx, int size) => idx * chunkSize + chunkSize <= size ? chunkSize : size - idx * chunkSize;
}

// MARK: Hashing

String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

Future<String> sha256OfFile(File file) async => (await sha256.bind(file.openRead()).first).toString();

// MARK: Results

class TransferProgress {
  const TransferProgress(this.doneBytes, this.totalBytes);
  final int doneBytes;
  final int totalBytes;
  double get fraction => totalBytes == 0 ? 1 : doneBytes / totalBytes;
}

class UploadResult {
  UploadResult(this.sha256, this.size,
      {this.alreadyComplete = false, this.chunksSent = 0, this.chunksSkipped = 0, this.retries = 0, required this.hashMs, required this.totalMs});
  final String sha256;
  final int size;
  final bool alreadyComplete;
  final int chunksSent;
  final int chunksSkipped;
  final int retries;
  final int hashMs;
  final int totalMs;

  Map<String, Object> toJson() => {
        'sha256': sha256,
        'size': size,
        'alreadyComplete': alreadyComplete,
        'chunksSent': chunksSent,
        'chunksSkipped': chunksSkipped,
        'retries': retries,
        'hashMs': hashMs,
        'totalMs': totalMs,
      };
}

class DownloadResult {
  DownloadResult(this.sha256, this.size, {required this.chunksResumed, required this.retries, required this.totalMs});
  final String sha256;
  final int size;
  final int chunksResumed;
  final int retries;
  final int totalMs;

  Map<String, Object> toJson() =>
      {'sha256': sha256, 'size': size, 'chunksResumed': chunksResumed, 'retries': retries, 'totalMs': totalMs};
}

// MARK: Private

class _Blob {
  _Blob(this.id, this.size, this.chunkSize, this.chunkCount, this.complete);
  factory _Blob.fromJson(Map<String, dynamic> j) => _Blob(j['id'] as String, (j['size'] as num).toInt(),
      (j['chunk_size'] as num).toInt(), (j['chunk_count'] as num).toInt(), j['complete'] == true);
  final String id;
  final int size;
  final int chunkSize;
  final int chunkCount;
  final bool complete;
}

class _Chunk {
  _Chunk(this.id, this.idx, this.sha256, this.file);
  factory _Chunk.fromJson(Map<String, dynamic> j) =>
      _Chunk(j['id'] as String, (j['idx'] as num).toInt(), j['sha256'] as String, j['data'] as String);
  final String id;
  final int idx;
  final String sha256;

  /// The stored file name (PocketBase adds a random suffix).
  final String file;
}

/// Protected files need a short-lived token on the URL.
class _FileToken {
  _FileToken(this.pb);
  final PbClient pb;
  String? _token;
  DateTime _at = DateTime(0);
  Future<String>? _pending;

  Future<String> get({required bool refresh}) {
    if (!refresh && _token != null && DateTime.now().difference(_at) < const Duration(seconds: 60)) {
      return Future.value(_token!);
    }
    return _pending ??= pb.json('POST', '/api/files/token').then((r) {
      _token = r['token'] as String;
      _at = DateTime.now();
      return _token!;
    }).whenComplete(() => _pending = null);
  }
}
