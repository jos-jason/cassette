import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

/// An export to read: the Swift app's `.casset` package folder, or a zip
/// (this app's `.cassette`, or a Swift folder someone zipped, with or
/// without its top folder).
abstract class CassetPackage {
  /// Name to show, without `.casset` / `.zip`.
  String get name;

  /// A small file (the manifest, a picture), or null if it isn't there.
  Future<Uint8List?> read(String relative);

  /// The file's size, or null if it isn't there.
  Future<int?> sizeOf(String relative);

  /// The file itself, when the package is a folder on disk.
  File? localFile(String relative);

  /// Writes the file to [dest] (big audio files: off the UI thread).
  Future<void> extract(String relative, File dest);

  Future<void> close();

  static Future<CassetPackage> open(String path) async {
    if (await FileSystemEntity.isDirectory(path)) {
      final dir = Directory(path);
      if (!await File(p.join(path, 'manifest.json')).exists()) throw const FileSystemException('No manifest.json in the folder');
      return _FolderPackage(dir);
    }
    return _ZipPackage.open(path);
  }

  /// Whether a dropped or picked path is an export rather than audio.
  static bool looksLike(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.cassette') || lower.endsWith('.casset') || lower.endsWith('.zip')) return true;
    return FileSystemEntity.isDirectorySync(path) && File(p.join(path, 'manifest.json')).existsSync() && Directory(p.join(path, 'books')).existsSync();
  }
}

String _displayName(String path) {
  var name = p.basename(path);
  for (final ext in ['.zip', '.cassette', '.casset']) {
    if (name.toLowerCase().endsWith(ext)) name = name.substring(0, name.length - ext.length);
  }
  return name;
}

class _FolderPackage implements CassetPackage {
  _FolderPackage(this.dir);
  final Directory dir;

  @override
  String get name => _displayName(dir.path);

  File _file(String relative) => File(p.joinAll([dir.path, ...relative.split('/')]));

  @override
  Future<Uint8List?> read(String relative) async {
    final f = _file(relative);
    return await f.exists() ? f.readAsBytes() : null;
  }

  @override
  Future<int?> sizeOf(String relative) async {
    final f = _file(relative);
    return await f.exists() ? f.length() : null;
  }

  @override
  File? localFile(String relative) => _file(relative);

  @override
  Future<void> extract(String relative, File dest) async {
    await _file(relative).copy(dest.path);
  }

  @override
  Future<void> close() async {}
}

class _ZipPackage implements CassetPackage {
  _ZipPackage(this.path, this._input, this._archive, this._prefix);

  final String path;
  final InputFileStream _input;
  final Archive _archive;

  /// The folder inside the zip that holds `manifest.json` ('' or 'X.casset/').
  final String _prefix;

  static Future<_ZipPackage> open(String path) async {
    final input = InputFileStream(path);
    try {
      final archive = ZipDecoder().decodeStream(input);
      final manifests = [
        for (final f in archive)
          if (f.isFile && p.posix.basename(f.name) == 'manifest.json' && !f.name.startsWith('__MACOSX/')) f.name,
      ]..sort((a, b) => a.length.compareTo(b.length));
      if (manifests.isEmpty) throw const FileSystemException('Not a Cassette export: there\'s no manifest.json in it');
      final dir = p.posix.dirname(manifests.first);
      return _ZipPackage(path, input, archive, dir == '.' ? '' : '$dir/');
    } catch (_) {
      await input.close();
      rethrow;
    }
  }

  @override
  String get name => _displayName(path);

  ArchiveFile? _entry(String relative) => _archive.findFile('$_prefix$relative');

  @override
  Future<Uint8List?> read(String relative) async => _entry(relative)?.readBytes();

  @override
  Future<int?> sizeOf(String relative) async => _entry(relative)?.size;

  @override
  File? localFile(String relative) => null;

  @override
  Future<void> extract(String relative, File dest) async {
    if (_entry(relative) == null) throw FileSystemException('Missing from the export', relative);
    final (zip, name, out) = (path, '$_prefix$relative', dest.path);
    await Isolate.run(() {
      final input = InputFileStream(zip);
      final output = OutputFileStream(out);
      try {
        ZipDecoder().decodeStream(input).findFile(name)!.writeContent(output);
      } finally {
        output.closeSync();
        input.closeSync();
      }
    });
  }

  @override
  Future<void> close() => _input.close();
}

/// One file to put in an export zip.
typedef ZipItem = ({String name, String? source, Uint8List? bytes});

/// Writes [items] to a zip at [dest], stored without compression (audio
/// and pictures are already compressed), streaming each file so a big
/// library never sits in memory. Runs off the UI thread; [onItem] hears
/// after each item with the bytes written so far.
Future<void> writeCassetZip(String dest, List<ZipItem> items, {void Function(int itemsDone, int bytesDone)? onItem}) async {
  final progress = ReceivePort();
  final sub = progress.listen((m) {
    final (done, bytes) = m as (int, int);
    onItem?.call(done, bytes);
  });
  final send = progress.sendPort;
  try {
    await _runWriter(dest, items, send);
  } catch (_) {
    await File(dest).delete().catchError((Object _) => File(dest));
    rethrow;
  } finally {
    await sub.cancel();
    progress.close();
  }
}

/// Separate from [writeCassetZip] so the isolate's closure holds only
/// what it can be sent: paths, bytes and the port.
Future<void> _runWriter(String dest, List<ZipItem> items, SendPort send) => Isolate.run(() => _writeZip(dest, items, send));

void _writeZip(String dest, List<ZipItem> items, SendPort send) {
  final encoder = ZipFileEncoder();
  encoder.create(dest, level: ZipFileEncoder.store);
  var bytes = 0;
  try {
    for (final (i, item) in items.indexed) {
      if (item.source case final source?) {
        // As addFileSync, but closing each file once it's written.
        final input = InputFileStream(source);
        try {
          encoder.addArchiveFile(ArchiveFile.stream(item.name, input)..lastModTime = File(source).lastModifiedSync().millisecondsSinceEpoch ~/ 1000);
          bytes += input.length;
        } finally {
          input.closeSync();
        }
      } else {
        final data = item.bytes!;
        encoder.addArchiveFile(ArchiveFile.bytes(item.name, data)..compression = CompressionType.none);
        bytes += data.length;
      }
      send.send((i + 1, bytes));
    }
  } finally {
    encoder.closeSync();
  }
}
