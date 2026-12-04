import 'dart:convert';
import 'dart:io';

import 'backend.dart';
import 'change.dart';
import 'folder_store.dart';

/// Sync through a folder that something else keeps the same on every
/// device: Dropbox, iCloud Drive, Syncthing, or just a folder on this
/// computer for testing (plan §3, Backend B).
///
/// ```
/// <folder>/devices/<device ID>.jsonl   one change per line
/// <folder>/blobs/<sha256>              audio and pictures, named by hash
/// ```
///
/// Each device appends only to its own file, so two devices never write
/// the same file and the folder's provider never makes "conflicted
/// copies". Everyone reads every file. The cursor is how far into each
/// file this device has read; a line still being copied in (no newline
/// yet) waits for the next pull.
///
/// A file is copied in as `blobs/<sha256>.part` and renamed when it's
/// all there, so a half-copied file never has its real name; a stopped
/// copy carries on from the part. The reader checks the hash.
///
/// The folder itself is a [FolderStore]: a directory, or on Android a
/// folder picked with the system's picker.
class FolderSyncBackend implements SyncBackend {
  /// Sync through a folder on disk. [materialize]: see [LocalFolderStore].
  FolderSyncBackend(Directory root, String deviceId, {Future<void> Function(String path)? materialize})
      : this.over(LocalFolderStore(root, materialize: materialize), deviceId);

  /// Sync through any kind of folder.
  FolderSyncBackend.over(this.store, this.deviceId);

  final FolderStore store;
  final String deviceId;

  @override
  String get id => store.id;

  static String _blob(String sha256) => 'blobs/$sha256';

  String get _own => 'devices/$deviceId.jsonl';

  /// Throws [SyncFolderMissing] when the folder isn't there, rather than
  /// quietly making it: a folder that went (an unplugged drive, a
  /// provider signed out) shouldn't look like a new, empty library.
  Future<void> _check() async {
    if (!await store.rootExists()) throw SyncFolderMissing(store.label);
  }

  @override
  Future<void> push(List<Change> changes) async {
    if (changes.isEmpty) return;
    await _check();
    final text = StringBuffer();
    for (final c in changes) {
      text.writeln(jsonEncode(c.toJson()));
    }
    await store.append(_own, utf8.encode(text.toString()));
  }

  @override
  Future<PullPage> pull(String? cursor, {int limit = 500}) async {
    await _check();
    final offsets = cursor == null ? <String, int>{} : Map<String, int>.from(jsonDecode(cursor) as Map);
    final changes = <Change>[];
    var more = false;
    final files = [for (final f in await store.list('devices')) if (f.name.endsWith('.jsonl')) f.name]..sort();
    for (final name in files) {
      final device = name.replaceFirst(RegExp(r'\.jsonl$'), '');
      final path = 'devices/$name';
      var at = offsets[device] ?? 0;
      int length;
      try {
        length = await store.size(path);
      } catch (_) {
        continue; // Not fetched yet: the next sync tries again.
      }
      if (length < at) at = 0; // Replaced (a restored backup): read it again.
      if (length == at) continue;
      if (changes.length >= limit) {
        more = true;
        break;
      }
      final bytes = await store.read(path, at, length);
      var start = 0;
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] != 0x0a) continue;
        final line = utf8.decode(bytes.sublist(start, i)).trim();
        start = i + 1;
        if (line.isNotEmpty) {
          try {
            changes.add(Change.fromJson(Map<String, Object?>.from(jsonDecode(line) as Map)));
          } on FormatException {
            // A damaged line: skip it rather than stop syncing for good.
          }
        }
        if (changes.length >= limit) {
          more = start < bytes.length || more;
          break;
        }
      }
      offsets[device] = at + start;
      if (changes.length >= limit && offsets[device]! < length) more = true;
    }
    return PullPage(changes, jsonEncode(offsets), more: more);
  }

  @override
  Future<bool> hasFile(String sha256) async {
    await _check();
    return store.exists(_blob(sha256));
  }

  @override
  Future<void> uploadFile(String sha256, File file, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    await _check();
    final dest = _blob(sha256);
    if (await store.exists(dest)) return;
    final part = '$dest.part';
    final size = await file.length();
    var have = await store.exists(part) ? await store.size(part) : 0;
    if (have > size) have = 0;
    onBytes?.call(have);
    await store.copyIn(file, part, have, onBytes: onBytes, cancelled: cancelled);
    await store.rename(part, dest);
  }

  @override
  Future<void> downloadFile(String sha256, File part, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    await _check();
    final source = _blob(sha256);
    if (!await store.exists(source)) throw SyncFileMissing(sha256);
    await part.parent.create(recursive: true);
    final size = await store.size(source);
    var have = await part.exists() ? await part.length() : 0;
    if (have > size) have = 0;
    onBytes?.call(have);
    await store.copyOut(source, part, have, onBytes: onBytes, cancelled: cancelled);
  }

  @override
  Future<List<StoredFile>> listFiles() async {
    await _check();
    return [
      for (final f in await store.list('blobs'))
        if (RegExp(r'^[0-9a-f]{64}$').hasMatch(f.name)) StoredFile(f.name, f.size, f.modified),
    ];
  }

  @override
  Future<void> deleteFile(String sha256) async {
    await _check();
    await store.delete(_blob(sha256));
  }
}

class SyncFolderMissing implements Exception {
  const SyncFolderMissing(this.path);
  final String path;

  @override
  String toString() => "Can't find the sync folder at $path";
}
