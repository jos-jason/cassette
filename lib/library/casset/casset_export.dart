import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../data/file_store.dart';
import '../../data/library_repository.dart';
import '../../domain/models.dart';
import '../../platform/native_files.dart';
import 'casset_manifest.dart';
import 'casset_package.dart';

class ExportProgress {
  const ExportProgress(this.bytesDone, this.bytesTotal);
  final int bytesDone, bytesTotal;
  double get fraction => bytesTotal == 0 ? 1 : bytesDone / bytesTotal;
}

class ExportReport {
  ExportReport(this.exported, this.missing);
  final List<Book> exported;

  /// Books left out because their audio isn't on this device.
  final List<Book> missing;
}

class NothingToExportException implements Exception {
  const NothingToExportException();
  @override
  String toString() => 'None of their audio is on this device.';
}

/// Writes books to a `.casset` zip (manifest v3): their audio, pictures,
/// details, position and bookmarks, and with [includeCollections] the
/// manual collections they're in.
class CassetExporter {
  CassetExporter(this.repo, this.store, {this.native = const NativeFiles(), DateTime Function()? now}) : _now = now ?? DateTime.now;

  final LibraryRepository repo;
  final FileStore store;
  final NativeFiles native;
  final DateTime Function() _now;

  /// This app's zip. Not `.casset`: on Apple devices the Swift app owns
  /// that extension as a folder package, so a zip with it would show as
  /// a broken package there.
  static const extension = 'cassette';

  static String fileName(List<Book> books, {bool library = false}) {
    final base = books.length == 1 && !library ? books.single.title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim() : 'Cassette Library';
    return '${base.isEmpty ? 'Audiobook' : base}.$extension';
  }

  Future<ExportReport> export(List<Book> books, String dest, {bool includeCollections = false, void Function(ExportProgress)? onProgress}) async {
    final items = <ZipItem>[];
    final entries = <CassetBook>[];
    final exported = <Book>[], missing = <Book>[];

    for (final book in books) {
      final files = await repo.getBookFiles(book.id);
      final sources = <File>[];
      for (final f in files) {
        final file = await _locate(f);
        if (file != null && await file.exists()) sources.add(file);
      }
      if (files.isEmpty || sources.length != files.length) {
        missing.add(book);
        continue;
      }
      final dir = 'books/${book.id}';
      final cassetFiles = <CassetFile>[];
      for (final (i, f) in files.indexed) {
        final ext = p.extension(f.fileName).isEmpty ? p.extension(sources[i].path) : p.extension(f.fileName);
        final name = files.length == 1 ? 'audio$ext' : 'audio-${(i + 1).toString().padLeft(2, '0')}$ext';
        items.add((name: '$dir/$name', source: sources[i].path, bytes: null));
        cassetFiles.add(CassetFile(name: name, originalName: f.fileName, title: f.title, duration: f.duration));
      }

      final pictures = <CassetPicture, String>{};
      for (final art in await repo.getArt(book.id)) {
        final local = art.localPath;
        if (local == null) continue;
        final file = store.artFile(local);
        if (!await file.exists()) continue;
        final picture = switch (art.kind) {
          ArtKind.embedded => CassetPicture.artwork,
          ArtKind.cover => CassetPicture.cover,
          ArtKind.cassetteCover => CassetPicture.cassetteCover,
          ArtKind.boxArt => CassetPicture.boxArt,
        };
        final name = '${picture.baseName}${p.extension(local).isEmpty ? '.jpg' : p.extension(local)}';
        pictures[picture] = name;
        items.add((name: '$dir/$name', source: file.path, bytes: null));
      }

      final progress = await repo.getProgress(book.id);
      final bookmarks = await repo.watchBookmarks(book.id).first;
      entries.add(
        CassetBook(
          key: book.id,
          title: book.title,
          subtitle: book.subtitle,
          author: book.author,
          series: book.series,
          bookNumber: book.bookNumber,
          genre: book.genre,
          duration: book.duration,
          lastPosition: progress?.position ?? Duration.zero,
          customColorHex: book.customColorHex,
          customTextColorHex: book.customTextColorHex,
          boxArtPrompt: book.boxArtPrompt,
          bookmarks: [for (final m in bookmarks) CassetBookmark(id: m.id, time: m.time, label: m.label, colorName: m.color.storageName, note: m.note)],
          pictures: pictures,
          files: cassetFiles,
          dateAdded: book.dateAdded,
          lastInteracted: book.lastInteracted,
          listenedAt: progress?.listenedAt,
        ),
      );
      exported.add(book);
    }
    if (exported.isEmpty) throw const NothingToExportException();

    final ids = {for (final b in exported) b.id};
    final collections = !includeCollections
        ? const <CassetCollection>[]
        : [
            for (final g in await repo.watchGroups().first)
              if (g.bookIds.any(ids.contains)) CassetCollection(id: g.id, name: g.name, bookKeys: g.bookIds.where(ids.contains).toList()),
          ];
    final manifest = CassetManifest(version: CassetManifest.currentVersion, exportDate: _now(), books: entries, collections: collections);
    final manifestBytes = Uint8List.fromList(utf8.encode(manifest.encode()));

    // The manifest first, so a reader finds it straight away.
    final all = <ZipItem>[(name: 'manifest.json', source: null, bytes: manifestBytes), ...items];
    var total = manifestBytes.length;
    for (final i in items) {
      total += await File(i.source!).length();
    }
    onProgress?.call(ExportProgress(0, total));
    await writeCassetZip(dest, all, onItem: (_, bytes) => onProgress?.call(ExportProgress(bytes, total)));
    onProgress?.call(ExportProgress(total, total));
    return ExportReport(exported, missing);
  }

  /// The file on this device, getting sandbox access back for a linked
  /// file on macOS.
  Future<File?> _locate(BookFile f) async {
    if (f.storageMode == StorageMode.linked && f.bookmark != null && native.usesBookmarks) {
      try {
        final r = await native.resolveBookmark(f.bookmark!);
        return File(r.path);
      } catch (_) {
        return null;
      }
    }
    return store.audioFile(f);
  }
}
