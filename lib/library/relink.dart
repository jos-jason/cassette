import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../data/file_store.dart';
import '../data/library_repository.dart';
import '../domain/models.dart';
import '../platform/native_files.dart';
import 'import_plan.dart';
import 'importer.dart';

/// Giving a book whose audio is missing its file again ("Repair a missing
/// or moved audio file" in the Swift app). The book keeps its ID, place,
/// bookmarks, pictures and collections; only its files change.
///
/// The matching rules are pure functions, so they're tested without a
/// device; [Relinker] does the copying and saving.

/// A book in the library whose audio isn't on this device.
class MissingBook {
  const MissingBook(this.book, this.files);
  final Book book;

  /// Its file records, in play order (empty for a book that never had any).
  final List<BookFile> files;
}

/// Whether two lengths are close enough to be the same recording: within
/// 2 %, or 30 s for short books. An unknown length matches anything.
bool similarLength(Duration a, Duration b) {
  if (a <= Duration.zero || b <= Duration.zero) return true;
  final tolerance = math.max(a.inMilliseconds * 0.02, 30000);
  return (a - b).inMilliseconds.abs() <= tolerance;
}

/// Whether the files a book is made of can be played here. A linked file
/// on macOS is looked up through its bookmark first, since the sandbox
/// hides it until then.
class AudioChecker {
  AudioChecker(this.store, {this.native = const NativeFiles()});
  final FileStore store;
  final NativeFiles native;

  Future<bool> isAvailable(List<BookFile> files) async {
    if (files.isEmpty) return false;
    for (final f in files) {
      if (f.localPath == null) return false;
      final bookmark = f.bookmark;
      if (f.storageMode == StorageMode.linked && bookmark != null && native.usesBookmarks) {
        try {
          final r = await native.resolveBookmark(bookmark);
          if (!r.accessible || !await File(r.path).exists()) return false;
        } catch (_) {
          return false;
        }
        continue;
      }
      if (!await store.audioFile(f)!.exists()) return false;
    }
    return true;
  }

  /// The IDs of [books] whose audio is missing. Books from an
  /// Audiobookshelf server aren't: they stream or download (and one whose
  /// download went streams again). A book that came from another device
  /// through sync ([AudioStatus.remoteOnly]) is, until its audio can be
  /// downloaded (sync's next slice): finding the file, or importing it,
  /// gives it its audio.
  Future<Set<String>> missing(List<Book> books, Map<String, List<BookFile>> files) async => {
        for (final b in books)
          if (!b.isFromServer && (b.audioStatus != AudioStatus.local || !await isAvailable(files[b.id] ?? const []))) b.id,
      };
}

/// Puts files picked for a book in its play order, or null when they
/// can't be its files. A book of several files needs as many, matched by
/// their original names or else taken in play order. A one-file book
/// takes whatever was picked (several files make it a book of several).
List<ScannedFile>? orderPicked(List<BookFile> bookFiles, List<ScannedFile> picked) {
  if (picked.isEmpty) return null;
  if (bookFiles.length <= 1) return picked.length == 1 ? picked : orderFiles(picked);
  if (picked.length != bookFiles.length) return null;
  final byName = {for (final f in picked) f.fileName.toLowerCase(): f};
  if (byName.length == picked.length) {
    final named = [for (final bf in bookFiles) byName[bf.fileName.toLowerCase()]];
    if (named.every((f) => f != null)) return named.cast<ScannedFile>();
  }
  return orderFiles(picked);
}

/// Why a picked file might not be the book's.
enum RelinkDoubt {
  none,

  /// Its length is quite different from the book's.
  differentLength,
}

/// Checks picked [files] against [book] before relinking. The same
/// fingerprint settles it. Otherwise only the length is compared: a
/// re-tagged copy of the same recording has a different fingerprint, and
/// asking about every one would be noise.
RelinkDoubt checkRelink(Book book, List<ScannedFile> files, {String? fingerprint}) {
  if (fingerprint != null && fingerprint == book.fingerprint) return RelinkDoubt.none;
  final total = files.fold(Duration.zero, (sum, f) => sum + f.duration);
  return similarLength(book.duration, total) ? RelinkDoubt.none : RelinkDoubt.differentLength;
}

/// "Find missing audio" in a folder: for each missing book, the files in
/// [found] that are surely its, in play order. A book is left out when
/// nothing matches, or when the match is unclear (two candidates, or a
/// file two books want).
Map<String, List<ScannedFile>> matchFolder(List<MissingBook> missing, List<ScannedFile> found) {
  final proposals = <String, List<ScannedFile>>{};
  final claims = <String, int>{};
  for (final m in missing) {
    final files = _findIn(m, found);
    if (files == null) continue;
    proposals[m.book.id] = files;
    for (final f in files) {
      claims[f.path] = (claims[f.path] ?? 0) + 1;
    }
  }
  return {
    for (final MapEntry(:key, :value) in proposals.entries)
      if (value.every((f) => claims[f.path] == 1)) key: value,
  };
}

List<ScannedFile>? _findIn(MissingBook m, List<ScannedFile> found) {
  // 1. Every file by its original name, and its size when that's known.
  if (m.files.isNotEmpty) {
    final byName = <ScannedFile>[];
    for (final bf in m.files) {
      final c = found.where((f) => _sameFile(bf, f)).toList();
      if (c.length != 1) break;
      byName.add(c.single);
    }
    if (byName.length == m.files.length) return byName;
  }

  // 2. By title and length, which needs a known length.
  if (m.book.duration <= Duration.zero) return null;
  final title = _norm(m.book.title);
  if (title.isEmpty) return null;

  // One file titled (or named) as the book.
  final single = found
      .where((f) =>
          (_norm(f.metadata.title ?? '') == title || _norm(f.metadata.album ?? '') == title || _norm(f.baseName) == title) &&
          similarLength(m.book.duration, f.duration))
      .toList();
  // A folder of tracks whose album is the book's title.
  final folders = <String, List<ScannedFile>>{};
  for (final f in found) {
    if (_norm(f.metadata.album ?? '') == title) folders.putIfAbsent(f.folder, () => []).add(f);
  }
  final tracks = [
    for (final files in folders.values)
      if (files.length > 1 && similarLength(m.book.duration, files.fold(Duration.zero, (s, f) => s + f.duration))) files,
  ];
  // A folder of tracks of the right total length beats one of its own
  // tracks that happens to carry the album title.
  if (tracks.length == 1) return orderFiles(tracks.single);
  if (tracks.isEmpty && single.length == 1) return single;
  return null;
}

/// Pairs books about to be imported with missing books they're the audio
/// of: the same files (names and sizes), or the same title and length.
/// Only clear pairs; each missing book at most once.
Map<ProposedBook, MissingBook> matchImports(List<ProposedBook> books, List<MissingBook> missing) {
  final out = <ProposedBook, MissingBook>{};
  final used = <String>{};
  for (final b in books) {
    final title = _norm(b.title);
    final c = missing.where((m) {
      if (used.contains(m.book.id)) return false;
      final sameFiles = m.files.isNotEmpty &&
          m.files.length == b.files.length &&
          [for (final (i, bf) in m.files.indexed) _sameFile(bf, b.files[i])].every((v) => v) &&
          m.files.every((bf) => bf.sizeBytes > 0);
      final sameBook = m.book.duration > Duration.zero && title.isNotEmpty && _norm(m.book.title) == title && similarLength(m.book.duration, b.duration);
      return sameFiles || sameBook;
    }).toList();
    if (c.length == 1) {
      out[b] = c.single;
      used.add(c.single.book.id);
    }
  }
  return out;
}

bool _sameFile(BookFile bf, ScannedFile f) =>
    f.fileName.toLowerCase() == bf.fileName.toLowerCase() && (bf.sizeBytes <= 0 || f.sizeBytes == bf.sizeBytes);

/// Lower case, letters and digits only, so "The Hobbit: An Unexpected…"
/// and "the hobbit an unexpected" compare equal.
String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

/// Gives a book new audio files, copied in (D1) or, on desktop, linked.
class Relinker {
  Relinker(this.repo, this.store, {this.native = const NativeFiles()});

  final LibraryRepository repo;
  final FileStore store;
  final NativeFiles native;

  /// Relinks [book] to [files] (in play order). Everything else about the
  /// book stays; its length and fingerprint become the new files', and
  /// it gets the files' picture only if it has none. If copying fails,
  /// the book is left as it was.
  Future<Book> relink(Book book, List<ScannedFile> files, {bool link = false, void Function(int bytes)? onBytes, String? fingerprint}) async {
    if (files.isEmpty) throw ArgumentError('No files to relink "${book.title}" to');
    final old = await repo.getBookFiles(book.id);
    final fp = fingerprint ?? await bookFingerprint([for (final f in files) File(f.path)]);
    final titles = ProposedBook(files: files, title: book.title).fileTitles;

    final copied = <String>[];
    final next = <BookFile>[];
    try {
      for (final (i, f) in files.indexed) {
        final String location;
        String? bookmark;
        if (link) {
          location = File(f.path).absolute.path;
          bookmark = await native.createBookmark(location);
          onBytes?.call(f.sizeBytes);
        } else {
          location = await store.copyIn(book.id, i, File(f.path), onBytes: onBytes);
          copied.add(location);
        }
        // Keep the records (and chapter names the user may know) when
        // the book has as many files as before.
        final previous = old.length == files.length ? old[i] : null;
        next.add(BookFile(
          id: previous?.id ?? LibraryRepository.newId(),
          bookId: book.id,
          ordinal: i,
          fileName: f.fileName,
          title: previous != null && previous.title.isNotEmpty ? previous.title : titles[i],
          sizeBytes: f.sizeBytes,
          duration: f.duration,
          localPath: location,
          storageMode: link ? StorageMode.linked : StorageMode.managed,
          bookmark: bookmark,
        ));
      }
      await repo.saveBookFiles(book.id, next);
    } catch (_) {
      for (final c in copied) {
        final file = File(p.join(store.libraryDir.path, c));
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }

    // Old copies in the library folder that are no longer used (a book of
    // several files relinked to one, say). Linked files are the user's.
    final kept = {for (final f in next) f.localPath};
    for (final o in old) {
      if (o.storageMode != StorageMode.managed || o.localPath == null || kept.contains(o.localPath)) continue;
      final file = store.audioFile(o)!;
      if (await file.exists()) await file.delete();
    }

    // Whatever else changed meanwhile (an edit, a "recent" stamp) stays.
    final latest = await repo.getBook(book.id) ?? book;
    final total = files.fold(Duration.zero, (sum, f) => sum + f.duration);
    final updated = latest.copyWith(
      duration: total > Duration.zero ? total : null,
      fingerprint: () => fp,
      audioStatus: AudioStatus.local,
    );
    await repo.saveBook(updated);

    final art = await repo.getArt(book.id);
    if (!art.any((a) => a.kind == ArtKind.embedded || a.kind == ArtKind.cover)) {
      await saveFoundArt(repo, store, book.id, files, files.map((f) => f.coverPath).nonNulls.firstOrNull);
    }
    return updated;
  }
}
