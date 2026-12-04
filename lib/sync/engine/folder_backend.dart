import 'dart:convert';
import 'dart:io';

import 'backend.dart';
import 'change.dart';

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
/// [materialize] is for folders whose provider keeps files only online
/// until they're used (iCloud Drive on iOS): it's called with a file's path
/// before the file is read, and returns when the file is on this device.
/// A file such a provider hasn't fetched may show up as `.name.icloud`;
/// it's treated as the file it stands for.
class FolderSyncBackend implements SyncBackend {
  FolderSyncBackend(this.root, this.deviceId, {this.materialize});

  final Directory root;
  final String deviceId;
  final Future<void> Function(String path)? materialize;

  @override
  String get id => 'folder:${root.path}';

  Directory get _devices => Directory('${root.path}/devices');

  Directory get _blobs => Directory('${root.path}/blobs');

  File _blob(String sha256) => File('${_blobs.path}/$sha256');

  File get _own => File('${_devices.path}/$deviceId.jsonl');

  /// Whether [f] is there, or is there only online (a `.name.icloud` stub).
  Future<bool> _has(File f) async {
    if (await f.exists()) return true;
    if (materialize == null) return false;
    final name = f.uri.pathSegments.last;
    return File('${f.parent.path}/.$name.icloud').exists();
  }

  /// Brings [f] onto this device if it's only online.
  Future<void> _local(File f) async {
    final m = materialize;
    if (m != null) await m(f.path);
  }

  /// Throws [SyncFolderMissing] when the folder isn't there, rather than
  /// quietly making it: a folder that went (an unplugged drive, a
  /// provider signed out) shouldn't look like a new, empty library.
  Future<void> _check() async {
    if (!await root.exists()) throw SyncFolderMissing(root.path);
  }

  @override
  Future<void> push(List<Change> changes) async {
    if (changes.isEmpty) return;
    await _check();
    await _devices.create(recursive: true);
    final text = StringBuffer();
    for (final c in changes) {
      text.writeln(jsonEncode(c.toJson()));
    }
    await _own.writeAsString(text.toString(), mode: FileMode.append, flush: true);
  }

  @override
  Future<PullPage> pull(String? cursor, {int limit = 500}) async {
    await _check();
    final offsets = cursor == null ? <String, int>{} : Map<String, int>.from(jsonDecode(cursor) as Map);
    final changes = <Change>[];
    var more = false;
    if (await _devices.exists()) {
      final files = await _devices
          .list()
          .where((f) => f is File && _logName(f) != null)
          .map((f) => File('${_devices.path}/${_logName(f)}'))
          .toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        final device = f.uri.pathSegments.last.replaceFirst(RegExp(r'\.jsonl$'), '');
        var at = offsets[device] ?? 0;
        try {
          await _local(f);
        } catch (_) {
          continue; // Not fetched yet: the next sync tries again.
        }
        if (!await f.exists()) continue;
        final length = await f.length();
        if (length < at) at = 0; // Replaced (a restored backup): read it again.
        if (length == at) continue;
        if (changes.length >= limit) {
          more = true;
          break;
        }
        final bytes = await _read(f, at, length);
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
    }
    return PullPage(changes, jsonEncode(offsets), more: more);
  }

  /// The log's real name for a file in `devices/`: itself, or what an
  /// online-only stub stands for. Null when it isn't a log.
  String? _logName(FileSystemEntity f) {
    var name = f.uri.pathSegments.last;
    if (materialize != null && name.startsWith('.') && name.endsWith('.icloud')) {
      name = name.substring(1, name.length - '.icloud'.length);
    }
    return name.endsWith('.jsonl') ? name : null;
  }

  @override
  Future<bool> hasFile(String sha256) async {
    await _check();
    return _has(_blob(sha256));
  }

  @override
  Future<void> uploadFile(String sha256, File file, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    await _check();
    final dest = _blob(sha256);
    if (await _has(dest)) return;
    await _blobs.create(recursive: true);
    final part = File('${dest.path}.part');
    final size = await file.length();
    var have = await part.exists() ? await part.length() : 0;
    if (have > size) have = 0;
    onBytes?.call(have);
    await copyOnto(file, part, have, onBytes: onBytes, cancelled: cancelled);
    await part.rename(dest.path);
  }

  @override
  Future<void> downloadFile(String sha256, File part, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    await _check();
    final source = _blob(sha256);
    if (!await _has(source)) throw SyncFileMissing(sha256);
    await _local(source);
    if (!await source.exists()) throw SyncFileMissing(sha256);
    await part.parent.create(recursive: true);
    final size = await source.length();
    var have = await part.exists() ? await part.length() : 0;
    if (have > size) have = 0;
    onBytes?.call(have);
    await copyOnto(source, part, have, onBytes: onBytes, cancelled: cancelled);
  }

  @override
  Future<List<StoredFile>> listFiles() async {
    await _check();
    if (!await _blobs.exists()) return const [];
    final out = <StoredFile>[];
    await for (final f in _blobs.list(followLinks: false)) {
      if (f is! File) continue;
      var name = f.uri.pathSegments.last;
      if (materialize != null && name.startsWith('.') && name.endsWith('.icloud')) {
        // Online only: the size isn't known here, and the date is the stub's.
        name = name.substring(1, name.length - '.icloud'.length);
        if (RegExp(r'^[0-9a-f]{64}$').hasMatch(name)) out.add(StoredFile(name, 0, await f.lastModified()));
        continue;
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(name)) continue;
      out.add(StoredFile(name, await f.length(), await f.lastModified()));
    }
    return out;
  }

  @override
  Future<void> deleteFile(String sha256) async {
    await _check();
    final f = _blob(sha256);
    if (await f.exists()) await f.delete();
    final stub = File('${f.parent.path}/.$sha256.icloud');
    if (materialize != null && await stub.exists()) await stub.delete();
  }

  static Future<List<int>> _read(File f, int from, int to) async {
    final raf = await f.open();
    try {
      await raf.setPosition(from);
      return await raf.read(to - from);
    } finally {
      await raf.close();
    }
  }
}

class SyncFolderMissing implements Exception {
  const SyncFolderMissing(this.path);
  final String path;

  @override
  String toString() => "Can't find the sync folder at $path";
}
