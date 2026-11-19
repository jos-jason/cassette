import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../data/file_store.dart';
import '../data/library_repository.dart';
import '../domain/models.dart';
import '../media/fingerprint.dart';
import '../platform/native_files.dart';
import 'import_plan.dart';

class ImportProgress {
  const ImportProgress({required this.bookIndex, required this.bookCount, required this.title, required this.bytesDone, required this.bytesTotal});
  final int bookIndex;
  final int bookCount;
  final String title;
  final int bytesDone;
  final int bytesTotal;
  double get fraction => bytesTotal == 0 ? 1 : bytesDone / bytesTotal;
}

class ImportReport {
  final imported = <Book>[];
  final skipped = <SkippedFile>[];
  final failed = <(String title, Object error)>[];

  /// Brought in with their details but no audio (moving from the Swift
  /// app, when a file couldn't be found or didn't fit).
  final withoutAudio = <Book>[];
}

/// Adds proposed books to the library (D1): copies their audio into the
/// app's library folder, or with [link] (desktop) leaves it where it is
/// and remembers the path (plus a bookmark on macOS). Pictures are always
/// copied; they're small.
class Importer {
  Importer(this.repo, this.store, {DateTime Function()? now, this.native = const NativeFiles()}) : _now = now ?? DateTime.now;

  final LibraryRepository repo;
  final FileStore store;
  final NativeFiles native;
  final DateTime Function() _now;

  Future<ImportReport> run(List<ProposedBook> books, {bool link = false, void Function(ImportProgress)? onProgress}) async {
    final report = ImportReport();
    final total = books.fold<int>(0, (sum, b) => sum + b.sizeBytes);
    var done = 0;
    for (final (i, book) in books.indexed) {
      void progress() => onProgress?.call(
          ImportProgress(bookIndex: i, bookCount: books.length, title: book.title, bytesDone: done, bytesTotal: total));
      progress();
      try {
        final fingerprint = await bookFingerprint(book.files.map((f) => File(f.path)).toList());
        if (await repo.findByFingerprint(fingerprint) != null) {
          report.skipped.add(SkippedFile(book.files.first.path, SkipReason.duplicate, book.title));
          done += book.sizeBytes;
          continue;
        }
        final saved = await _importOne(book, fingerprint, link, (bytes) {
          done += bytes;
          progress();
        });
        report.imported.add(saved);
      } catch (e) {
        report.failed.add((book.title, e));
      }
    }
    return report;
  }

  Future<Book> _importOne(ProposedBook proposed, String fingerprint, bool link, void Function(int) onBytes) async {
    final bookId = LibraryRepository.newId();
    try {
      final titles = proposed.fileTitles;
      final files = <BookFile>[];
      for (final (i, f) in proposed.files.indexed) {
        final String location;
        String? bookmark;
        if (link) {
          location = File(f.path).absolute.path;
          bookmark = await native.createBookmark(location);
          onBytes(f.sizeBytes);
        } else {
          location = await store.copyIn(bookId, i, File(f.path), onBytes: onBytes);
        }
        files.add(BookFile(
          id: LibraryRepository.newId(),
          bookId: bookId,
          ordinal: i,
          fileName: f.fileName,
          title: titles[i],
          sizeBytes: f.sizeBytes,
          duration: f.duration,
          localPath: location,
          storageMode: link ? StorageMode.linked : StorageMode.managed,
          bookmark: bookmark,
        ));
      }

      final now = _now();
      final book = Book(
        id: bookId,
        title: proposed.title,
        author: proposed.author,
        genre: proposed.genre,
        duration: proposed.duration,
        dateAdded: now,
        lastInteracted: now,
        fingerprint: fingerprint,
      );
      await repo.saveBook(book);
      await repo.saveBookFiles(bookId, files);

      await saveFoundArt(repo, store, bookId, proposed.files, proposed.coverPath);
      return book;
    } catch (_) {
      await store.deleteBookAudio(bookId);
      if (await repo.getBook(bookId) != null) await repo.deleteBook(bookId);
      rethrow;
    }
  }
}

/// Saves the picture found with a book's files: embedded art first, as in
/// the Swift app; else an image found next to the files. Both count as
/// found at import, so "remove custom cover" never removes them.
Future<void> saveFoundArt(LibraryRepository repo, FileStore store, String bookId, List<ScannedFile> files, String? coverPath) async {
  final embedded = files.map((f) => f.metadata.artwork).nonNulls.firstOrNull;
  final bytes = embedded?.bytes ?? (coverPath == null ? null : await File(coverPath).readAsBytes());
  if (bytes == null) return;
  final (hash, path) = await store.saveArt(bytes);
  await repo.saveArt(BookArt(bookId: bookId, kind: ArtKind.embedded, sha256: hash, localPath: path));
}

/// A book's fingerprint: its file's, or for a multi-file book a hash of
/// its files' fingerprints in order, so the same tracks imported the same
/// way on two devices match.
Future<String> bookFingerprint(List<File> files) async {
  if (files.length == 1) return fingerprintFile(files.single);
  final parts = [for (final f in files) await fingerprintFile(f)];
  return 'v1m:${sha256.convert(utf8.encode(parts.join('\n')))}';
}
