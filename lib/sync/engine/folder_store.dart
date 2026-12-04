import 'dart:io';

import 'backend.dart';

/// A file in a [FolderStore].
class FolderEntry {
  const FolderEntry(this.name, this.size, this.modified);
  final String name;
  final int size;
  final DateTime modified;
}

/// The files of the sync folder, whatever kind of folder it is: a plain
/// directory ([LocalFolderStore]), or on Android a tree the user picked
/// with the system's folder picker, which can't be opened by path
/// (`SafFolderStore`). Paths are relative to the folder, with `/`:
/// `devices/<id>.jsonl`, `blobs/<sha256>`.
abstract class FolderStore {
  /// Names this folder in the sync backend's ID.
  String get id;

  /// What to call the folder in an error message.
  String get label;

  /// False when the folder itself is gone.
  Future<bool> rootExists();

  /// The files directly in [dir] (not folders); empty if there's no [dir].
  Future<List<FolderEntry>> list(String dir);

  Future<bool> exists(String path);

  /// Bytes in the file; throws if it isn't there.
  Future<int> size(String path);

  /// Bytes [from] to [to] of the file.
  Future<List<int>> read(String path, int from, int to);

  /// Adds [bytes] to the end of the file, making it (and its folders) if need be.
  Future<void> append(String path, List<int> bytes);

  /// Renames within the folder, replacing what's at [to].
  Future<void> rename(String from, String to);

  Future<void> delete(String path);

  static const chunk = 4 * 1024 * 1024;

  /// Puts [source] (from [have] bytes in) at [path]: from the start when
  /// [have] is 0, else on the end of what's there.
  Future<void> copyIn(File source, String path, int have, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    if (have == 0 && await exists(path)) await delete(path);
    final raf = await source.open();
    try {
      final length = await raf.length();
      var at = have;
      await raf.setPosition(at);
      while (at < length) {
        if (cancelled?.call() ?? false) throw const FileTransferCancelled();
        final bytes = await raf.read(length - at < chunk ? length - at : chunk);
        if (bytes.isEmpty) break;
        await append(path, bytes);
        at += bytes.length;
        onBytes?.call(bytes.length);
      }
      if (have == 0 && length == 0) await append(path, const []);
    } finally {
      await raf.close();
    }
  }

  /// Puts the file at [path] (from [have] bytes in) into [dest]: from the
  /// start when [have] is 0, else on the end of what's there.
  Future<void> copyOut(String path, File dest, int have, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    final length = await size(path);
    final sink = dest.openWrite(mode: have == 0 ? FileMode.write : FileMode.append);
    try {
      var at = have;
      while (at < length) {
        if (cancelled?.call() ?? false) throw const FileTransferCancelled();
        final to = length - at < chunk ? length : at + chunk;
        final bytes = await read(path, at, to);
        if (bytes.isEmpty) break;
        sink.add(bytes);
        at += bytes.length;
        onBytes?.call(bytes.length);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }
}

/// A folder on this computer's disk.
///
/// [materialize] is for folders whose provider keeps files only online
/// until they're used (iCloud Drive on iOS): it's called with a file's path
/// before the file is read, and returns when the file is on this device.
/// A file such a provider hasn't fetched may show up as `.name.icloud`;
/// it's treated as the file it stands for.
class LocalFolderStore extends FolderStore {
  LocalFolderStore(this.root, {this.materialize});

  final Directory root;
  final Future<void> Function(String path)? materialize;

  @override
  String get id => 'folder:${root.path}';

  @override
  String get label => root.path;

  File _file(String path) => File('${root.path}/$path');

  File _stub(String path) {
    final f = _file(path);
    return File('${f.parent.path}/.${f.uri.pathSegments.last}.icloud');
  }

  Future<void> _local(String path) async {
    final m = materialize;
    if (m != null) await m(_file(path).path);
  }

  @override
  Future<bool> rootExists() => root.exists();

  @override
  Future<List<FolderEntry>> list(String dir) async {
    final d = Directory('${root.path}/$dir');
    if (!await d.exists()) return const [];
    final out = <FolderEntry>[];
    await for (final f in d.list(followLinks: false)) {
      if (f is! File) continue;
      var name = f.uri.pathSegments.last;
      var size = -1;
      if (materialize != null && name.startsWith('.') && name.endsWith('.icloud')) {
        // Online only: the size isn't known until it's fetched.
        name = name.substring(1, name.length - '.icloud'.length);
        size = 0;
      }
      out.add(FolderEntry(name, size < 0 ? await f.length() : size, await f.lastModified()));
    }
    return out;
  }

  @override
  Future<bool> exists(String path) async {
    if (await _file(path).exists()) return true;
    return materialize != null && await _stub(path).exists();
  }

  @override
  Future<int> size(String path) async {
    await _local(path);
    return _file(path).length();
  }

  @override
  Future<List<int>> read(String path, int from, int to) async {
    await _local(path);
    final raf = await _file(path).open();
    try {
      await raf.setPosition(from);
      return await raf.read(to - from);
    } finally {
      await raf.close();
    }
  }

  @override
  Future<void> append(String path, List<int> bytes) async {
    final f = _file(path);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes, mode: FileMode.append, flush: true);
  }

  @override
  Future<void> rename(String from, String to) async {
    await _file(from).rename(_file(to).path);
  }

  @override
  Future<void> delete(String path) async {
    final f = _file(path);
    if (await f.exists()) await f.delete();
    if (materialize != null && await _stub(path).exists()) await _stub(path).delete();
  }

  @override
  Future<void> copyIn(File source, String path, int have, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    final dest = _file(path);
    await dest.parent.create(recursive: true);
    await copyOnto(source, dest, have, onBytes: onBytes, cancelled: cancelled);
  }

  @override
  Future<void> copyOut(String path, File dest, int have, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    await _local(path);
    await copyOnto(_file(path), dest, have, onBytes: onBytes, cancelled: cancelled);
  }
}
