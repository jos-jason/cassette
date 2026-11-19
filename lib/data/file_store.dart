import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../domain/models.dart';
import '../media/metadata/audio_metadata.dart';

/// The app's own folders for audio and pictures (D1: imports are copied
/// in). Paths stored in the database are relative to these folders, since
/// the app's container path changes on iOS updates.
///
/// ```
/// <root>/Library/<book id>/<NN> <original name>   audio
/// <root>/Art/<sha256>.<jpg|png>                   pictures, shared by hash
/// ```
class FileStore {
  FileStore(this.root);

  final Directory root;

  Directory get libraryDir => Directory(p.join(root.path, 'Library'));
  Directory get artDir => Directory(p.join(root.path, 'Art'));

  /// The audio file on this device, or null when it's only on the server.
  File? audioFile(BookFile f) {
    final path = f.localPath;
    if (path == null) return null;
    return File(f.storageMode == StorageMode.linked ? path : p.join(libraryDir.path, path));
  }

  File artFile(String relativePath) => File(p.join(artDir.path, relativePath));

  /// Copies [source] into [bookId]'s folder and returns its relative path.
  /// Writes to a `.part` file first, so a failed copy never leaves a
  /// truncated file that looks complete. [onBytes] reports progress.
  Future<String> copyIn(String bookId, int ordinal, File source, {void Function(int bytes)? onBytes}) =>
      writeIn(bookId, ordinal, p.basename(source.path), (part) async {
        final sink = part.openWrite();
        try {
          await for (final chunk in source.openRead()) {
            sink.add(chunk);
            onBytes?.call(chunk.length);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
      });

  /// Like [copyIn], with [write] filling the file (for example from a
  /// zip). Returns the relative path.
  /// Where file [ordinal] of [bookId] goes in the library folder
  /// (relative): `<book id>/<NN> <name>`.
  String managedPath(String bookId, int ordinal, String fileName) =>
      p.join(bookId, '${(ordinal + 1).toString().padLeft(2, '0')} ${_safeName(fileName)}');

  File managedFile(String relative) => File(p.join(libraryDir.path, relative));

  Future<String> writeIn(String bookId, int ordinal, String fileName, Future<void> Function(File part) write) async {
    final relative = managedPath(bookId, ordinal, fileName);
    final dest = File(p.join(libraryDir.path, relative));
    await dest.parent.create(recursive: true);
    final part = File('${dest.path}.part');
    try {
      await write(part);
    } catch (_) {
      if (await part.exists()) await part.delete();
      rethrow;
    }
    await part.rename(dest.path);
    return relative;
  }

  /// Saves a picture by its hash (so the same cover is stored once) and
  /// returns (sha256, relative path).
  Future<(String, String)> saveArt(Uint8List bytes) async {
    final hash = sha256.convert(bytes).toString();
    final ext = Artwork.sniffMime(bytes) == 'image/png' ? 'png' : 'jpg';
    final relative = '$hash.$ext';
    final file = artFile(relative);
    if (!await file.exists()) {
      await artDir.create(recursive: true);
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
    }
    return (hash, relative);
  }

  /// Removes a book's copied audio. Linked files are the user's and are
  /// never touched. Art is shared by hash and cleaned up separately.
  Future<void> deleteBookAudio(String bookId) async {
    final dir = Directory(p.join(libraryDir.path, bookId));
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// Deletes art files nothing uses any more: pictures of removed books,
  /// replaced or removed covers. Pictures are stored once by hash and
  /// may be shared, so this is a sweep over the folder rather than a
  /// delete when a book goes. Leftover `.part` files older than an hour
  /// (a crash mid-write) go too. Returns how many files were deleted.
  Future<int> deleteUnusedArt(Set<String> used, {DateTime? now}) async {
    if (!await artDir.exists()) return 0;
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(hours: 1));
    var deleted = 0;
    await for (final e in artDir.list(followLinks: false)) {
      if (e is! File) continue;
      final name = p.basename(e.path);
      final stale = name.endsWith('.part') ? (await e.lastModified()).isBefore(cutoff) : !used.contains(name);
      if (stale) {
        await e.delete();
        deleted++;
      }
    }
    return deleted;
  }

  /// File names that are safe on every platform (Windows is the strictest).
  static String _safeName(String name) => name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_');
}
