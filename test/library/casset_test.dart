import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/library/casset/casset_export.dart';
import 'package:cassette/library/casset/casset_import.dart';
import 'package:cassette/library/casset/casset_manifest.dart';
import 'package:cassette/library/casset/casset_package.dart';
import 'package:cassette/library/import_plan.dart';
import 'package:cassette/library/import_scanner.dart';
import 'package:cassette/library/importer.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'importer_test.dart' show mp3;

const _bookId = '6F1C2A4E-9B7D-4C3E-8A21-5D0F9E7B3C10';
const _jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];
const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 9];

/// What the Swift app's `JSONEncoder` (.prettyPrinted, .sortedKeys,
/// .iso8601) writes for one book, manifest v2.
String swiftManifest({int version = 2, bool v1Bookmarks = false}) => '''
{
  "books" : {
    "$_bookId" : {
      "audioFileExtension" : "mp3",
      "author" : "Frank Herbert",
      "bookNumber" : "1",
      "bookmarks" : [
        ${v1Bookmarks ? '{ "label" : "Arrakis", "time" : 1.25 }' : '''{
          "colorName" : "blue",
          "id" : "0A6B1E7C-3D2F-4B8A-9C1D-2E3F4A5B6C7D",
          "label" : "Arrakis",
          "note" : "The spice must flow",
          "time" : 1.25
        }'''},
        {
          ${v1Bookmarks ? '' : '"colorName" : "default", "id" : "1B7C2F8D-4E3A-4C9B-8D2E-3F4A5B6C7D8E", "note" : "",'}
          "label" : "",
          "time" : 2
        }
      ],
      "boxArtPrompt" : "A desert",
      "customColorHex" : "#C8A165",
      "customTextColorHex" : "#1A1A1A",
      "duration" : 2.6122448979591835,
      "genre" : "Science Fiction",
      "hasArtwork" : true,
      "hasBoxArt" : false,
      "hasCassetteCover" : false,
      "hasCustomCover" : true,
      "lastPosition" : 1.5,
      "series" : "Dune",
      ${version >= 2 ? '"subtitle" : "Deluxe Edition",' : ''}
      "title" : "Dune"
    }
  },
  "exportDate" : "2026-11-10T09:30:00Z",
  "version" : $version
}''';

void main() {
  late Directory tmp;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;
  late CassetImporter importer;
  final now = DateTime.utc(2026, 11, 14, 12);

  Future<void> openLibrary(String name) async {
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock(name));
    store = FileStore(Directory(p.join(tmp.path, name)));
    importer = CassetImporter(repo, store, now: () => now);
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('casset_test');
    await openLibrary('app');
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  /// A Swift export: a `.casset` folder.
  Future<Directory> swiftPackage({String? manifest, bool audio = true, int seed = 0}) async {
    final dir = Directory(p.join(tmp.path, 'Dune$seed.casset'));
    final book = Directory(p.join(dir.path, 'books', _bookId));
    await book.create(recursive: true);
    await File(p.join(dir.path, 'manifest.json')).writeAsString(manifest ?? swiftManifest());
    if (audio) await File(p.join(book.path, 'audio.mp3')).writeAsBytes(mp3(title: 'Dune', seed: seed));
    await File(p.join(book.path, 'artwork.jpg')).writeAsBytes(_jpeg);
    await File(p.join(book.path, 'cover.jpg')).writeAsBytes(_png); // Swift calls a PNG .jpg too
    return dir;
  }

  Future<ImportReport> importPath(String path) async {
    final package = await CassetPackage.open(path);
    try {
      return await importer.run(package);
    } finally {
      await package.close();
    }
  }

  group('manifest', () {
    test('reads a Swift v2 manifest', () {
      final m = CassetManifest.parse(swiftManifest());
      expect(m.version, 2);
      expect(m.exportDate, DateTime.utc(2026, 11, 10, 9, 30));
      final b = m.books.single;
      expect(b.key, _bookId);
      expect((b.title, b.subtitle, b.author, b.series, b.bookNumber, b.genre), ('Dune', 'Deluxe Edition', 'Frank Herbert', 'Dune', '1', 'Science Fiction'));
      expect(b.duration.inMilliseconds, 2612);
      expect(b.lastPosition, const Duration(milliseconds: 1500));
      expect(b.files.single.name, 'audio.mp3');
      expect(b.pictures, {CassetPicture.artwork: 'artwork.jpg', CassetPicture.cover: 'cover.jpg'});
      expect(b.bookmarks.first.id, '0A6B1E7C-3D2F-4B8A-9C1D-2E3F4A5B6C7D');
      expect(b.bookmarks.first.colorName, 'blue');
      expect(b.bookmarks.last.time, const Duration(seconds: 2));
    });

    test('reads what the Swift app\'s own encoder writes', () {
      // Made by the Swift app's ExportedBook / CassetManifest / Bookmark
      // with its JSONEncoder settings (note the escaped slash).
      final m = CassetManifest.parse(File('test/library/fixtures/swift_manifest_v2.json').readAsStringSync());
      final b = m.books.single;
      expect(b.title, 'Dune / Part "One"');
      expect(b.customColorHex, '#C8A165');
      expect(b.customTextColorHex, isNull);
      expect(b.pictures.keys, [CassetPicture.artwork]);
      expect(b.bookmarks.first.note, 'Spice\nmust flow');
      expect(b.bookmarks.map((x) => x.id), everyElement(hasLength(36)));
      expect(m.exportDate, DateTime.utc(2025, 11, 10, 9, 30));
    });

    test('reads a v1 manifest: no subtitle, bookmarks without IDs or colors', () {
      final b = CassetManifest.parse(swiftManifest(version: 1, v1Bookmarks: true)).books.single;
      expect(b.subtitle, '');
      expect(b.bookmarks.first.id, isNull);
      expect(b.bookmarks.first.colorName, 'default');
      expect(b.bookmarks.first.note, '');
    });

    test('refuses a manifest from a newer app, and nonsense', () {
      expect(() => CassetManifest.parse('{"version": 4, "books": {}}'), throwsA(isA<CassetFormatException>()));
      expect(() => CassetManifest.parse('not json'), throwsA(isA<CassetFormatException>()));
      expect(() => CassetManifest.parse('{"version": 2}'), throwsA(isA<CassetFormatException>()));
    });

    test('writes what it reads, with dates as Swift writes them', () {
      final m = CassetManifest(
        version: 3,
        exportDate: DateTime.utc(2026, 11, 14, 8, 5, 3, 120),
        books: [
          CassetBook(
            key: 'k',
            title: 'T',
            duration: const Duration(milliseconds: 4500),
            files: const [CassetFile(name: 'audio-01.mp3', originalName: 'One.mp3', title: 'One', duration: Duration(seconds: 2))],
            pictures: const {CassetPicture.cover: 'cover.png'},
            bookmarks: const [CassetBookmark(id: 'b', time: Duration(milliseconds: 250), label: 'L', colorName: 'red', note: 'N')],
            dateAdded: DateTime.utc(2026, 1, 2),
          ),
        ],
        collections: const [CassetCollection(id: 'c', name: 'Bedtime', bookKeys: ['k'])],
      );
      final text = m.encode();
      expect(text, contains('"exportDate": "2026-11-14T08:05:03Z"'));
      // The Swift keys are all there.
      final json = (jsonDecode(text) as Map)['books']['k'] as Map;
      expect(json['audioFileExtension'], 'mp3');
      expect(json['hasCustomCover'], true);
      expect(json['hasArtwork'], false);
      final back = CassetManifest.parse(text);
      final b = back.books.single;
      expect(b.files.single.originalName, 'One.mp3');
      expect(b.files.single.duration, const Duration(seconds: 2));
      expect(b.pictures, {CassetPicture.cover: 'cover.png'});
      expect(b.bookmarks.single.note, 'N');
      expect(b.dateAdded, DateTime.utc(2026, 1, 2));
      expect(back.collections.single.bookKeys, ['k']);
    });
  });

  group('importing a Swift export', () {
    test('brings in the book, its pictures, position and bookmarks, keeping its IDs', () async {
      final report = await importPath((await swiftPackage()).path);
      expect(report.failed, isEmpty);
      final book = report.imported.single;
      expect(book.id, _bookId.toLowerCase());
      expect((book.title, book.subtitle, book.author, book.series, book.bookNumber), ('Dune', 'Deluxe Edition', 'Frank Herbert', 'Dune', '1'));
      expect((book.customColorHex, book.customTextColorHex, book.boxArtPrompt), ('#C8A165', '#1A1A1A', 'A desert'));
      expect(book.dateAdded, now);

      final file = (await repo.getBookFiles(book.id)).single;
      expect(file.fileName, 'Dune.mp3');
      expect(file.storageMode, StorageMode.managed);
      expect(await store.audioFile(file)!.readAsBytes(), mp3(title: 'Dune'));
      expect(file.duration.inMilliseconds, 2612);

      final progress = await repo.getProgress(book.id);
      expect(progress!.position, const Duration(milliseconds: 1500));
      expect(progress.listenedAt.toUtc(), DateTime.utc(2026, 11, 10, 9, 30));

      final marks = await repo.watchBookmarks(book.id).first;
      expect([for (final m in marks) m.id], ['0a6b1e7c-3d2f-4b8a-9c1d-2e3f4a5b6c7d', '1b7c2f8d-4e3a-4c9b-8d2e-3f4a5b6c7d8e']);
      expect(marks.first.color, BookmarkColor.blue);
      expect(marks.first.note, 'The spice must flow');

      final art = {for (final a in await repo.getArt(book.id)) a.kind: a};
      expect(art.keys, unorderedEquals([ArtKind.embedded, ArtKind.cover]));
      expect(await store.artFile(art[ArtKind.cover]!.localPath!).readAsBytes(), _png);
      expect(art[ArtKind.cover]!.localPath, endsWith('.png'), reason: 'the real type, whatever the name in the export');
    });

    test('a v1 export gets fresh bookmark IDs', () async {
      final report = await importPath((await swiftPackage(manifest: swiftManifest(version: 1, v1Bookmarks: true))).path);
      final marks = await repo.watchBookmarks(report.imported.single.id).first;
      expect(marks, hasLength(2));
      expect(marks.map((m) => m.id).toSet(), hasLength(2));
    });

    test('importing the same export again adds nothing', () async {
      final dir = await swiftPackage();
      await importPath(dir.path);
      final again = await importPath(dir.path);
      expect(again.imported, isEmpty);
      expect(again.skipped, hasLength(1));
      expect(await repo.watchBooks().first, hasLength(1));
    });

    test('a book whose ID is taken by another book gets a new one', () async {
      await repo.saveBook(Book(id: _bookId.toLowerCase(), title: 'Something else', dateAdded: now, lastInteracted: now, fingerprint: 'other'));
      final book = (await importPath((await swiftPackage()).path)).imported.single;
      expect(book.id, isNot(_bookId.toLowerCase()));
      final marks = await repo.watchBookmarks(book.id).first;
      expect(marks.map((m) => m.id), isNot(contains('0a6b1e7c-3d2f-4b8a-9c1d-2e3f4a5b6c7d')));
    });

    test('a book with no audio in the export fails and leaves nothing behind', () async {
      final report = await importPath((await swiftPackage(audio: false)).path);
      expect(report.failed.single.$1, 'Dune');
      expect(await repo.watchBooks().first, isEmpty);
      expect(store.libraryDir.existsSync() ? store.libraryDir.listSync() : const [], isEmpty);
    });

    test('a Swift export that was zipped (deflated, in its folder) works too', () async {
      final dir = await swiftPackage();
      final zip = p.join(tmp.path, 'Dune.casset.zip');
      // As Finder's Compress does: deflated, inside the package's folder.
      final encoder = ZipFileEncoder()..create(zip);
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        encoder.addFileSync(f, p.posix.join(p.basename(dir.path), p.relative(f.path, from: dir.path)));
      }
      encoder.closeSync();
      expect(ZipDecoder().decodeBytes(File(zip).readAsBytesSync()).files.every((e) => e.name.startsWith('Dune0.casset/')), isTrue);
      final book = (await importPath(zip)).imported.single;
      expect(book.id, _bookId.toLowerCase());
      expect(await store.audioFile((await repo.getBookFiles(book.id)).single)!.readAsBytes(), mp3(title: 'Dune'));
    });
  });

  test('looksLike tells exports from audio', () async {
    final dir = await swiftPackage();
    expect(CassetPackage.looksLike(dir.path), isTrue);
    expect(CassetPackage.looksLike(p.join(tmp.path, 'x.casset')), isTrue);
    expect(CassetPackage.looksLike(p.join(tmp.path, 'x.cassette')), isTrue);
    expect(CassetPackage.looksLike(p.join(tmp.path, 'x.ZIP')), isTrue);
    expect(CassetPackage.looksLike(p.join(dir.path, 'books')), isFalse);
    expect(CassetPackage.looksLike(p.join(tmp.path, 'x.m4b')), isFalse);
  });

  group('exporting', () {
    /// A three-track book with a cover, bookmark, position and collection.
    Future<Book> makeBook() async {
      final source = await Directory(p.join(tmp.path, 'source', 'Series')).create(recursive: true);
      for (var i = 1; i <= 3; i++) {
        await File(p.join(source.path, 'Track $i.mp3')).writeAsBytes(mp3(album: 'Series', title: 'Part $i', artist: 'A', track: '$i', seed: i));
      }
      final scan = await scanForImport([source.path]);
      final plan = planImport(scan.files, skipped: scan.skipped);
      final book = (await Importer(repo, store).run(plan.books)).imported.single;
      final (hash, path) = await store.saveArt(Uint8List.fromList(_png));
      await repo.saveArt(BookArt(bookId: book.id, kind: ArtKind.cover, sha256: hash, localPath: path));
      await repo.saveBookmark(Bookmark(id: LibraryRepository.newId(), bookId: book.id, time: const Duration(seconds: 3), label: 'Here', color: BookmarkColor.green, note: 'n'));
      await repo.saveProgress(Progress(bookId: book.id, position: const Duration(seconds: 4), listenedAt: DateTime.utc(2026, 11, 13)));
      await repo.saveGroup('3c1d2e3f-0000-4000-8000-000000000001', 'Bedtime');
      await repo.appendToGroup('3c1d2e3f-0000-4000-8000-000000000001', book.id);
      return (await repo.getBook(book.id))!;
    }

    test('a whole-library zip carries everything to another device', () async {
      final book = await makeBook();
      final files = await repo.getBookFiles(book.id);
      final audio = [for (final f in files) await store.audioFile(f)!.readAsBytes()];
      final zip = p.join(tmp.path, CassetExporter.fileName([book, book]));
      expect(p.basename(zip), 'Cassette Library.cassette');
      expect(CassetExporter.fileName([book], library: true), 'Cassette Library.cassette');
      var lastProgress = 0.0;
      final report = await CassetExporter(repo, store, now: () => now).export([book], zip, includeCollections: true, onProgress: (e) => lastProgress = e.fraction);
      expect(report.exported.single.id, book.id);
      expect(lastProgress, 1.0);

      // Stored, not compressed, and the manifest first.
      final entries = ZipDecoder().decodeBytes(await File(zip).readAsBytes()).files;
      expect(entries.first.name, 'manifest.json');
      expect(entries.where((e) => e.name.contains('audio-0')).map((e) => p.posix.basename(e.name)), ['audio-01.mp3', 'audio-02.mp3', 'audio-03.mp3']);

      // A second device.
      await db.close();
      await openLibrary('other');
      final imported = (await importPath(zip)).imported.single;
      expect(imported.id, book.id);
      expect((imported.title, imported.author, imported.dateAdded.toUtc()), (book.title, book.author, book.dateAdded.toUtc()));
      final copies = await repo.getBookFiles(book.id);
      expect([for (final f in copies) f.title], [for (final f in files) f.title]);
      expect([for (final f in copies) f.fileName], [for (final f in files) f.fileName]);
      expect([for (final f in copies) f.duration], [for (final f in files) f.duration]);
      expect([for (final f in copies) await store.audioFile(f)!.readAsBytes()], audio);
      expect(imported.fingerprint, book.fingerprint);
      expect((await repo.getProgress(book.id))!.listenedAt.toUtc(), DateTime.utc(2026, 11, 13));
      final mark = (await repo.watchBookmarks(book.id).first).single;
      expect((mark.label, mark.color, mark.note, mark.time), ('Here', BookmarkColor.green, 'n', const Duration(seconds: 3)));
      final cover = (await repo.getArt(book.id)).where((a) => a.kind == ArtKind.cover).single;
      expect(await store.artFile(cover.localPath!).readAsBytes(), _png);
      final group = (await repo.watchGroups().first).single;
      expect(group.name, 'Bedtime');
      expect(group.bookIds, [book.id]);
    });

    test('collections join one already there with that name', () async {
      final book = await makeBook();
      final zip = p.join(tmp.path, 'lib.casset');
      await CassetExporter(repo, store).export([book], zip, includeCollections: true);
      await db.close();
      await openLibrary('other');
      await repo.saveGroup('99999999-0000-4000-8000-000000000009', 'Bedtime');
      await importPath(zip);
      final groups = await repo.watchGroups().first;
      expect(groups.single.id, '99999999-0000-4000-8000-000000000009');
      expect(groups.single.bookIds, hasLength(1));
    });

    test('books whose audio is gone are left out', () async {
      final book = await makeBook();
      final gone = Book(id: 'gone', title: 'Gone', dateAdded: now, lastInteracted: now);
      await repo.saveBook(gone);
      final zip = p.join(tmp.path, 'x.casset');
      final report = await CassetExporter(repo, store).export([book, gone], zip);
      expect(report.missing.single.id, 'gone');
      expect(() => CassetExporter(repo, store).export([gone], p.join(tmp.path, 'y.casset')), throwsA(isA<NothingToExportException>()));
      expect(File(p.join(tmp.path, 'y.casset')).existsSync(), isFalse);
    });

    test('a one-book export is named after the book', () {
      final b = Book(id: 'x', title: 'Dune: Part 1/2', dateAdded: now, lastInteracted: now);
      expect(CassetExporter.fileName([b]), 'Dune_ Part 1_2.cassette');
    });
  });
}
