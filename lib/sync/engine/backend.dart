import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'change.dart';

/// Where changes and files go between devices: PocketBase (Phase 8) or a
/// cloud folder (Phase 9). Files (audio and pictures) are named by their
/// SHA-256, so the same file is never stored twice.
abstract class SyncBackend {
  /// A name for this backend and account, so each keeps its own place
  /// in [pull].
  String get id;

  /// Stores [changes], in order. Throws when it can't; nothing is lost,
  /// since they stay in the change log until this succeeds.
  Future<void> push(List<Change> changes);

  /// Changes stored after [cursor] (null: from the start), at most
  /// [limit], with the cursor to carry on from.
  Future<PullPage> pull(String? cursor, {int limit = 500});

  /// Whether the file with this SHA-256 is stored, complete.
  Future<bool> hasFile(String sha256);

  /// Stores [file] as [sha256]. Carries on from what an earlier try got
  /// to; [onBytes] reports each part sent. Throws [FileTransferCancelled]
  /// when [cancelled] says so, leaving what it has for next time.
  Future<void> uploadFile(String sha256, File file, {void Function(int bytes)? onBytes, bool Function()? cancelled});

  /// Writes the stored file to [part] (a `.part` file: carries on from
  /// its length). The caller checks the hash and renames it. Throws
  /// [SyncFileMissing] when the file isn't stored.
  Future<void> downloadFile(String sha256, File part, {void Function(int bytes)? onBytes, bool Function()? cancelled});

  /// Every stored file, for the space used and for clearing out files
  /// nothing uses any more.
  Future<List<StoredFile>> listFiles();

  Future<void> deleteFile(String sha256);
}

/// A backend that can say when another device has sent something, so it
/// arrives at once and not at the next timed sync.
abstract class LiveChanges {
  /// An event each time there is (probably) something new to pull, other
  /// than what [ownDevice] sent. Listening holds a connection open;
  /// cancel to close it. It reconnects by itself and never fails.
  Stream<void> remoteChanged(String ownDevice);
}

class StoredFile {
  const StoredFile(this.sha256, this.size, this.modified);
  final String sha256;
  final int size;
  final DateTime modified;
}

/// A file that should be stored isn't (yet): its device hasn't sent it,
/// or the folder's provider hasn't brought it here.
class SyncFileMissing implements Exception {
  const SyncFileMissing(this.sha256);
  final String sha256;

  @override
  String toString() => 'File $sha256 isn\'t in the sync folder';
}

class FileTransferCancelled implements Exception {
  const FileTransferCancelled();
}

/// Copies [from] (starting [offset] bytes in) onto the end of [to].
Future<void> copyOnto(File from, File to, int offset, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
  final sink = to.openWrite(mode: offset == 0 ? FileMode.write : FileMode.append);
  try {
    await for (final chunk in from.openRead(offset)) {
      if (cancelled?.call() ?? false) throw const FileTransferCancelled();
      sink.add(chunk);
      onBytes?.call(chunk.length);
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
}

Future<String> hashOfFile(File file) async => (await sha256.bind(file.openRead()).first).toString();

class PullPage {
  const PullPage(this.changes, this.cursor, {required this.more});
  final List<Change> changes;
  final String? cursor;
  final bool more;
}

/// A backend in memory: changes in the order they were pushed. For tests
/// with several devices in one process, and for the engine's own tests.
class MemorySyncBackend implements SyncBackend {
  MemorySyncBackend({this.id = 'memory'});

  @override
  final String id;

  final changes = <Change>[];

  /// Stored files, by hash, and when each was stored.
  final files = <String, List<int>>{};
  final storedAt = <String, DateTime>{};
  DateTime Function() now = DateTime.now;

  /// When set, every call fails with it (offline).
  Object? failWith;

  @override
  Future<void> push(List<Change> batch) async {
    if (failWith case final e?) throw e;
    // Through JSON, as over a network.
    changes.addAll([for (final c in batch) Change.fromJson(_roundTrip(c.toJson()))]);
  }

  @override
  Future<PullPage> pull(String? cursor, {int limit = 500}) async {
    if (failWith case final e?) throw e;
    final from = cursor == null ? 0 : int.parse(cursor);
    final to = (from + limit).clamp(0, changes.length);
    return PullPage([for (final c in changes.sublist(from, to)) Change.fromJson(_roundTrip(c.toJson()))], '$to', more: to < changes.length);
  }

  static Map<String, Object?> _roundTrip(Map<String, Object?> j) => Map<String, Object?>.from(jsonDecode(jsonEncode(j)) as Map);

  @override
  Future<bool> hasFile(String sha256) async {
    if (failWith case final e?) throw e;
    return files.containsKey(sha256);
  }

  @override
  Future<void> uploadFile(String sha256, File file, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    if (failWith case final e?) throw e;
    final bytes = await file.readAsBytes();
    if (cancelled?.call() ?? false) throw const FileTransferCancelled();
    files[sha256] = bytes;
    storedAt[sha256] = now();
    onBytes?.call(bytes.length);
  }

  @override
  Future<void> downloadFile(String sha256, File part, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    if (failWith case final e?) throw e;
    final bytes = files[sha256];
    if (bytes == null) throw SyncFileMissing(sha256);
    if (cancelled?.call() ?? false) throw const FileTransferCancelled();
    await part.parent.create(recursive: true);
    final have = await part.exists() ? await part.length() : 0;
    await part.writeAsBytes(bytes.sublist(have < bytes.length ? have : 0), mode: have < bytes.length && have > 0 ? FileMode.append : FileMode.write);
    onBytes?.call(bytes.length - have);
  }

  @override
  Future<List<StoredFile>> listFiles() async => [for (final e in files.entries) StoredFile(e.key, e.value.length, storedAt[e.key]!)];

  @override
  Future<void> deleteFile(String sha256) async {
    files.remove(sha256);
    storedAt.remove(sha256);
  }
}
