import 'dart:convert';
import 'dart:io';

import 'backend.dart';
import 'change.dart';
import 'folder_store.dart';
import 'log_compaction.dart';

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
/// A log that has grown long is replaced by its compacted form (see
/// [compactOwnLog]) as `devices/<device ID>.<n>.jsonl`, the next number
/// each time (the plain name is number 0). Everyone reads the newest log
/// of each device, from the start when it's a new one. The old one is
/// kept a day for anyone still reading it.
///
/// The folder itself is a [FolderStore]: a directory, or on Android a
/// folder picked with the system's picker.
class FolderSyncBackend implements SyncBackend, CompactsLog {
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

  /// Each device's newest log.
  Future<Map<String, _Log>> _logs() async {
    final out = <String, _Log>{};
    for (final f in await store.list('devices')) {
      final log = _Log.parse(f.name, f.size, f.modified);
      if (log == null) continue;
      final have = out[log.device];
      if (have == null || log.generation > have.generation) out[log.device] = log;
    }
    return out;
  }

  /// The log this device writes to now.
  Future<String> _own() async => (await _logs())[deviceId]?.path ?? 'devices/$deviceId.jsonl';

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
    await store.append(await _own(), utf8.encode(text.toString()));
  }

  @override
  Future<PullPage> pull(String? cursor, {int limit = 500}) async {
    await _check();
    // Where each device's log was read to: a number (the first log), or
    // [log number, bytes] for a later one.
    final read = <String, (int, int)>{};
    if (cursor != null) {
      for (final MapEntry(:key, :value) in (jsonDecode(cursor) as Map).entries) {
        read[key as String] = value is List ? ((value[0] as num).toInt(), (value[1] as num).toInt()) : (0, (value as num).toInt());
      }
    }
    final changes = <Change>[];
    var more = false;
    final logs = await _logs();
    for (final device in logs.keys.toList()..sort()) {
      final log = logs[device]!;
      var (generation, at) = read[device] ?? (0, 0);
      if (generation != log.generation) at = 0; // A newer log: from its start.
      int length;
      try {
        length = await store.size(log.path);
      } catch (_) {
        continue; // Not fetched yet: the next sync tries again.
      }
      if (length < at) at = 0; // Replaced (a restored backup): read it again.
      if (length == at) {
        read[device] = (log.generation, at);
        continue;
      }
      if (changes.length >= limit) {
        more = true;
        break;
      }
      final bytes = await store.read(log.path, at, length);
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
      read[device] = (log.generation, at + start);
      if (changes.length >= limit && at + start < length) more = true;
    }
    final offsets = {
      for (final MapEntry(:key, :value) in read.entries) key: value.$1 == 0 ? value.$2 : [value.$1, value.$2],
    };
    return PullPage(changes, jsonEncode(offsets), more: more);
  }

  /// How long a log that was replaced stays, for devices still reading it.
  static const keepOldLog = Duration(days: 1);

  var _noGainAt = -1;

  /// Once this device's log is [minBytes] long and a good part of it was
  /// overwritten since (edits to the same fields), writes it again with
  /// only what still counts, as the next log. A device that comes new to
  /// the folder then reads the library, not its whole history. Only this
  /// device's own log, so devices still never write the same file.
  @override
  Future<bool> compactOwnLog({DateTime? now, int minBytes = 1024 * 1024}) async {
    now ??= DateTime.now();
    await _check();
    final logs = await _logs();
    // Logs this device replaced a while ago.
    for (final f in await store.list('devices')) {
      final old = _Log.parse(f.name, f.size, f.modified);
      if (old != null && old.device == deviceId && old.generation < (logs[deviceId]?.generation ?? 0) && now.difference(f.modified) > keepOldLog) {
        await store.delete(old.path);
      }
    }
    final own = logs[deviceId];
    if (own == null) return false;
    final size = await store.size(own.path);
    if (size < minBytes || size < _noGainAt * 3 ~/ 2) return false;

    final bytes = await store.read(own.path, 0, size);
    final end = bytes.lastIndexOf(0x0a) + 1; // A line half written stays out.
    final all = <Change>[];
    var start = 0;
    for (var i = 0; i < end; i++) {
      if (bytes[i] != 0x0a) continue;
      final line = utf8.decode(bytes.sublist(start, i)).trim();
      start = i + 1;
      if (line.isEmpty) continue;
      try {
        all.add(Change.fromJson(Map<String, Object?>.from(jsonDecode(line) as Map)));
      } on FormatException {
        // Damaged: it was skipped by every reader, and goes.
      }
    }
    final kept = compactChanges(all, now: now);
    final text = StringBuffer();
    for (final c in kept) {
      text.writeln(jsonEncode(c.toJson()));
    }
    final out = utf8.encode(text.toString());
    if (out.length * 2 > size) {
      _noGainAt = size; // Not much to gain: look again when it's grown.
      return false;
    }
    final next = 'devices/$deviceId.${own.generation + 1}.jsonl';
    final part = '$next.part';
    if (await store.exists(part)) await store.delete(part);
    await store.append(part, out);
    await store.rename(part, next);
    _noGainAt = -1;
    return true;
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

/// One device's change log in the folder.
class _Log {
  const _Log(this.device, this.generation, this.path);

  final String device;
  final int generation;
  final String path;

  static final _name = RegExp(r'^(.+?)(?:\.(\d+))?\.jsonl$');

  static _Log? parse(String name, int size, DateTime modified) {
    final m = _name.firstMatch(name);
    if (m == null) return null;
    return _Log(m[1]!, int.parse(m[2] ?? '0'), 'devices/$name');
  }
}

class SyncFolderMissing implements Exception {
  const SyncFolderMissing(this.path);
  final String path;

  @override
  String toString() => "Can't find the sync folder at $path";
}
