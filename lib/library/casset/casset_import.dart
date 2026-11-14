import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../data/file_store.dart';
import '../../data/library_repository.dart';
import '../../domain/models.dart';
import '../../media/duration.dart';
import '../import_plan.dart' show SkipReason, SkippedFile;
import '../importer.dart';
import 'casset_manifest.dart';
import 'casset_package.dart';

/// Adds the books in a `.casset` export, from the Swift app or this one:
/// the audio is copied into the library, with the book's details,
/// pictures, position, bookmarks and (v3) collections.
///
/// - A book keeps its ID unless that ID is already in the library, as in
///   the Swift app, so the same book is the same book everywhere.
/// - A book whose audio is already in the library is skipped, so
///   importing the same export twice adds nothing (the Swift app added it
///   again). It still joins the export's collections.
class CassetImporter {
  CassetImporter(this.repo, this.store, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final LibraryRepository repo;
  final FileStore store;
  final DateTime Function() _now;

  /// Reads the manifest, for a first look before importing.
  static Future<CassetManifest> readManifest(CassetPackage package) async {
    final bytes = await package.read('manifest.json');
    if (bytes == null) throw const CassetFormatException('There\'s no manifest in it.');
    return CassetManifest.parse(utf8.decode(bytes, allowMalformed: true));
  }

  /// With [legacy] (moving from the Swift app on the same device): a
  /// book whose audio is missing still comes in with its details,
  /// position and bookmarks, and a book whose ID is already here was
  /// brought in by an earlier run, so it's skipped.
  Future<ImportReport> run(CassetPackage package, {void Function(ImportProgress)? onProgress, bool legacy = false}) async {
    final manifest = await readManifest(package);
    final report = ImportReport();

    // Sizes first, for the progress bar.
    final sizes = <String, int>{};
    for (final b in manifest.books) {
      for (final f in b.files) {
        sizes['${b.key}/${f.name}'] = await package.sizeOf(_path(b, f.name)) ?? 0;
      }
    }
    final total = sizes.values.fold(0, (a, b) => a + b);
    var done = 0, doneBefore = 0;

    final ids = <String, String>{}; // export key → book in this library
    for (final (i, b) in manifest.books.indexed) {
      void progress() => onProgress?.call(ImportProgress(bookIndex: i, bookCount: manifest.books.length, title: b.title, bytesDone: done, bytesTotal: total));
      progress();
      try {
        final noAudio = b.files.any((f) => sizes['${b.key}/${f.name}'] == 0);
        if (noAudio && !legacy) {
          throw const CassetFormatException('Its audio is missing from the export.');
        }
        final (book, duplicate) = await _importOne(package, manifest, b, (bytes) {
          done += bytes;
          progress();
        }, noAudio: noAudio, legacy: legacy);
        ids[b.key] = book.id;
        if (duplicate) {
          report.skipped.add(SkippedFile(b.title, SkipReason.duplicate, b.title));
        } else if (noAudio) {
          report.withoutAudio.add(book);
        } else {
          report.imported.add(book);
        }
      } catch (e) {
        report.failed.add((b.title, e));
      }
      // Skipped or failed books count as done too.
      doneBefore += b.files.fold(0, (sum, f) => sum + sizes['${b.key}/${f.name}']!);
      done = doneBefore;
      progress();
    }

    await _importCollections(manifest.collections, ids, keepEmpty: legacy);
    return report;
  }

  static String _path(CassetBook b, String name) => 'books/${b.key}/$name';

  /// Returns the book, and whether it was already in the library.
  Future<(Book, bool)> _importOne(
    CassetPackage package,
    CassetManifest manifest,
    CassetBook b,
    void Function(int) onBytes, {
    bool noAudio = false,
    bool legacy = false,
  }) async {
    if (legacy) {
      if (await repo.getBook(b.key.toLowerCase()) case final same?) return (same, true);
    }
    // Already here? A folder export can be checked before copying.
    final local = [for (final f in b.files) package.localFile(_path(b, f.name))];
    if (!noAudio && !legacy && local.every((f) => f != null)) {
      final existing = await repo.findByFingerprint(await bookFingerprint(local.cast<File>()));
      if (existing != null) return (existing, true);
    }

    final exportedId = b.key.toLowerCase();
    final keepId = _isUuid(exportedId) && await repo.getBook(exportedId) == null;
    final bookId = keepId ? exportedId : LibraryRepository.newId();
    try {
      final files = <BookFile>[];
      for (final (i, f) in b.files.indexed) {
        if (noAudio) {
          files.add(
            BookFile(
              id: LibraryRepository.newId(),
              bookId: bookId,
              ordinal: i,
              fileName: f.originalName ?? f.name,
              title: f.title,
              sizeBytes: 0,
              duration: f.duration ?? (b.files.length == 1 ? b.duration : Duration.zero),
            ),
          );
          continue;
        }
        final name = f.originalName ?? (b.files.length == 1 ? '${_safeTitle(b.title)}${p.extension(f.name)}' : f.name);
        final relative = await store.writeIn(bookId, i, name, (part) => package.extract(_path(b, f.name), part));
        final file = File(p.join(store.libraryDir.path, relative));
        final size = await file.length();
        onBytes(size);
        var duration = f.duration ?? (b.files.length == 1 ? b.duration : Duration.zero);
        if (duration == Duration.zero) duration = await readDuration(file) ?? Duration.zero;
        files.add(
          BookFile(
            id: LibraryRepository.newId(),
            bookId: bookId,
            ordinal: i,
            fileName: name,
            title: f.title,
            sizeBytes: size,
            duration: duration,
            localPath: relative,
            storageMode: StorageMode.managed,
          ),
        );
      }

      // A zip export can only be checked once it's out.
      final fingerprint = noAudio ? null : await bookFingerprint([for (final f in files) store.audioFile(f)!]);
      // Moving a library over, two books may share audio on purpose; they
      // stay two books (an earlier run is recognised by ID instead).
      if (fingerprint != null && !legacy) {
        if (await repo.findByFingerprint(fingerprint) case final existing?) {
          await store.deleteBookAudio(bookId);
          return (existing, true);
        }
      }

      final now = _now();
      final total = files.fold(Duration.zero, (sum, f) => sum + f.duration);
      final book = Book(
        id: bookId,
        title: b.title,
        subtitle: b.subtitle,
        author: b.author,
        series: b.series,
        bookNumber: b.bookNumber,
        genre: b.genre,
        duration: total > Duration.zero ? total : b.duration,
        dateAdded: b.dateAdded ?? now,
        lastInteracted: b.lastInteracted ?? now,
        customColorHex: parseHexColor(b.customColorHex) == null ? null : b.customColorHex,
        customTextColorHex: parseHexColor(b.customTextColorHex) == null ? null : b.customTextColorHex,
        boxArtPrompt: b.boxArtPrompt,
        fingerprint: fingerprint,
      );
      await repo.saveBook(book);
      await repo.saveBookFiles(bookId, files);

      for (final MapEntry(key: kind, value: name) in b.pictures.entries) {
        final bytes = await package.read(_path(b, name));
        if (bytes == null || bytes.isEmpty) continue;
        final (hash, path) = await store.saveArt(bytes);
        await repo.saveArt(BookArt(bookId: bookId, kind: _artKind(kind), sha256: hash, localPath: path));
      }

      if (b.lastPosition > Duration.zero) {
        await repo.saveProgress(Progress(bookId: bookId, position: b.lastPosition, listenedAt: b.listenedAt ?? manifest.exportDate));
      }
      for (final m in b.bookmarks) {
        final id = m.id?.toLowerCase();
        await repo.saveBookmark(
          Bookmark(
            // Bookmarks keep their IDs along with their book.
            id: keepId && id != null && _isUuid(id) ? id : LibraryRepository.newId(),
            bookId: bookId,
            time: m.time,
            label: m.label,
            color: BookmarkColor.fromStorageName(m.colorName),
            note: m.note,
          ),
        );
      }
      return (book, false);
    } catch (_) {
      await store.deleteBookAudio(bookId);
      if (await repo.getBook(bookId) != null) await repo.deleteBook(bookId);
      rethrow;
    }
  }

  /// Adds the books to the export's collections: the same collection if
  /// it's here (by ID, then by name), else a new one.
  /// With [keepEmpty] (moving a library over), empty ones come too.
  Future<void> _importCollections(List<CassetCollection> collections, Map<String, String> ids, {bool keepEmpty = false}) async {
    if (collections.isEmpty) return;
    final existing = await repo.watchGroups().first;
    for (final c in collections) {
      final members = [for (final k in c.bookKeys) ?ids[k]];
      if ((members.isEmpty && !keepEmpty) || c.name.trim().isEmpty) continue;
      final id = c.id.toLowerCase();
      final match = existing.where((g) => g.id == id).firstOrNull ?? existing.where((g) => g.name == c.name).firstOrNull;
      final groupId = match?.id ?? (_isUuid(id) ? id : LibraryRepository.newId());
      if (match == null) await repo.saveGroup(groupId, c.name);
      for (final bookId in members) {
        await repo.appendToGroup(groupId, bookId);
      }
    }
  }

  static ArtKind _artKind(CassetPicture p) => switch (p) {
    CassetPicture.artwork => ArtKind.embedded,
    CassetPicture.cover => ArtKind.cover,
    CassetPicture.cassetteCover => ArtKind.cassetteCover,
    CassetPicture.boxArt => ArtKind.boxArt,
  };

  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  static bool _isUuid(String s) => _uuid.hasMatch(s);

  static String _safeTitle(String title) => title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
}
