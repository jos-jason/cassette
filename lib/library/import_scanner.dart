import 'dart:io';

import 'package:path/path.dart' as p;

import '../media/byte_source.dart';
import '../media/chapters/chapters.dart';
import '../media/duration.dart';
import '../media/metadata/metadata.dart';
import 'import_plan.dart';

/// Extensions read as audio (D4). The contents decide the format; the
/// extension only decides which files are worth opening.
const importExtensions = {'.m4b', '.m4a', '.mp3'};

/// Audio files Cassette can't play, reported rather than silently ignored.
const _audibleExtensions = {'.aa', '.aax', '.aaxc'};
const _otherAudioExtensions = {'.flac', '.ogg', '.oga', '.opus', '.wav', '.wma', '.aac', '.aiff', '.aif', '.m4p', '.mp4', '.mka'};

class ScanProgress {
  const ScanProgress(this.done, this.total, this.current);
  final int done;
  final int total;
  final String current;
}

class ScanResult {
  ScanResult(this.files, this.skipped);
  final List<ScannedFile> files;
  final List<SkippedFile> skipped;
}

/// Reads the files at [paths]: audio files, and folders searched to any
/// depth (hidden files and folders are skipped, as in the Swift app).
Future<ScanResult> scanForImport(List<String> paths, {void Function(ScanProgress)? onProgress}) async {
  final candidates = <(String path, String root)>[];
  for (final path in paths) {
    if (await FileSystemEntity.isDirectory(path)) {
      await for (final e in Directory(path).list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = p.relative(e.path, from: path);
        if (p.split(rel).any((part) => part.startsWith('.'))) continue;
        candidates.add((e.path, path));
      }
    } else {
      candidates.add((path, p.dirname(path)));
    }
  }
  candidates.sort((a, b) => naturalCompare(a.$1, b.$1));

  final files = <ScannedFile>[];
  final skipped = <SkippedFile>[];
  final covers = <String, String?>{};
  var done = 0;
  final audio = candidates.where((c) => _isAudioName(c.$1)).toList();
  for (final (path, root) in audio) {
    onProgress?.call(ScanProgress(done++, audio.length, p.basename(path)));
    final ext = p.extension(path).toLowerCase();
    if (_audibleExtensions.contains(ext)) {
      skipped.add(SkippedFile(path, SkipReason.audible));
      continue;
    }
    if (!importExtensions.contains(ext)) {
      skipped.add(SkippedFile(path, SkipReason.unsupportedFormat, ext.substring(1).toUpperCase()));
      continue;
    }
    try {
      files.add(await _scanFile(path, await _coverFor(path, root, covers)));
    } on _NotAudio {
      skipped.add(SkippedFile(path, SkipReason.unreadable, 'not an M4B, M4A or MP3 file inside'));
    } catch (e) {
      skipped.add(SkippedFile(path, SkipReason.unreadable, '$e'));
    }
  }
  onProgress?.call(ScanProgress(audio.length, audio.length, ''));
  return ScanResult(files, skipped);
}

bool _isAudioName(String path) {
  final ext = p.extension(path).toLowerCase();
  return importExtensions.contains(ext) || _audibleExtensions.contains(ext) || _otherAudioExtensions.contains(ext);
}

class _NotAudio implements Exception {}

Future<ScannedFile> _scanFile(String path, String? coverPath) async {
  final src = await FileByteSource.open(File(path));
  try {
    final format = await detectFormat(src);
    if (format == null) throw _NotAudio();
    final metadata = await readMetadataFrom(src);
    final duration = await readDurationFrom(src) ?? Duration.zero;
    // A broken chapter table shouldn't stop the import.
    final chapters = await readChaptersFrom(src).catchError((Object _) => const <Never>[]);
    return ScannedFile(
      path: path,
      sizeBytes: src.length,
      format: format,
      duration: duration,
      metadata: metadata,
      chapterCount: chapters.length,
      coverPath: coverPath,
    );
  } finally {
    await src.close();
  }
}

/// A cover image for [audioPath]: the Swift app's names first (cover.jpg,
/// folder.jpg...), then any image with "cover" in its name, looking in
/// the file's folder and then each parent up to the chosen [root].
Future<String?> _coverFor(String audioPath, String root, Map<String, String?> cache) async {
  var dir = p.dirname(audioPath);
  while (true) {
    final found = cache.containsKey(dir) ? cache[dir] : (cache[dir] = await _coverIn(Directory(dir)));
    if (found != null) return found;
    if (p.equals(dir, root) || !p.isWithin(root, dir)) return null;
    dir = p.dirname(dir);
  }
}

Future<String?> _coverIn(Directory dir) async {
  final standard = await findFolderCover(dir);
  if (standard != null) return standard.path;
  final named = <String>[];
  await for (final e in dir.list(followLinks: false)) {
    final name = p.basename(e.path).toLowerCase();
    if (e is File && !name.startsWith('.') && name.contains('cover') && folderCoverExtensions.contains(p.extension(name).replaceFirst('.', ''))) {
      named.add(e.path);
    }
  }
  named.sort(naturalCompare);
  return named.firstOrNull;
}
