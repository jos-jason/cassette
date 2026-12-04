import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/library/import_plan.dart';
import 'package:cassette/library/import_scanner.dart';
import 'package:cassette/library/importer.dart';
import 'package:cassette/platform/native_files.dart';
import 'package:cassette/playback/playback_controller.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../playback/playback_test.dart' show FakePlayer;
import 'importer_test.dart' show mp3;

/// Pretends to be macOS bookmarks: a bookmark is `bm:<path>`, and
/// [moved] sends a path somewhere else, as if the user had moved it.
class FakeNativeFiles extends NativeFiles {
  final moved = <String, String>{};
  final created = <String>[];

  @override
  bool get usesBookmarks => true;

  @override
  Future<String?> createBookmark(String path, {bool writable = false}) async {
    created.add(path);
    return 'bm:$path';
  }

  @override
  Future<ResolvedBookmark> resolveBookmark(String bookmark, {bool writable = false}) async {
    final original = bookmark.substring(3);
    final now = moved[original] ?? original;
    return ResolvedBookmark(now, accessible: true, refreshed: now == original ? null : 'bm:$now');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('storage_test');
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('t'));
    store = FileStore(Directory(p.join(tmp.path, 'app')));
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  group('unused art', () {
    test('deletes pictures nothing uses, and stale partial writes', () async {
      await store.artDir.create(recursive: true);
      File art(String name) => File(p.join(store.artDir.path, name));
      await art('used.jpg').writeAsBytes([1]);
      await art('unused.png').writeAsBytes([2]);
      await art('old.jpg.part').writeAsBytes([3]);
      await art('old.jpg.part').setLastModified(DateTime.now().subtract(const Duration(hours: 2)));
      await art('fresh.jpg.part').writeAsBytes([4]);

      expect(await store.deleteUnusedArt({'used.jpg'}), 2);
      expect(store.artDir.listSync().map((e) => p.basename(e.path)).toSet(), {'used.jpg', 'fresh.jpg.part'});
    });

    test('a removed picture or a removed book frees its file', () async {
      final b = Book(id: 'a', title: 'A', dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026));
      await repo.saveBook(b);
      await repo.saveBook(Book(id: 'b', title: 'B', dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026)));
      await repo.saveArt(const BookArt(bookId: 'a', kind: ArtKind.embedded, sha256: '1', localPath: 'one.jpg'));
      await repo.saveArt(const BookArt(bookId: 'a', kind: ArtKind.cover, sha256: '2', localPath: 'two.jpg'));
      await repo.saveArt(const BookArt(bookId: 'b', kind: ArtKind.embedded, sha256: '1', localPath: 'one.jpg'));
      expect(await repo.usedArtPaths(), {'one.jpg', 'two.jpg'});

      await repo.deleteArt('a', ArtKind.cover);
      expect(await repo.usedArtPaths(), {'one.jpg'});
      await repo.deleteBook('a');
      expect(await repo.usedArtPaths(), {'one.jpg'}, reason: 'book b still shares the same picture');
      await repo.deleteBook('b');
      expect(await repo.usedArtPaths(), isEmpty);
    });
  });

  group('link in place', () {
    late FakeNativeFiles native;
    setUp(() => native = FakeNativeFiles());

    Future<(Book, List<File>)> importLinked() async {
      final folder = await Directory(p.join(tmp.path, 'My Books', 'Dune')).create(recursive: true);
      final files = [
        for (var i = 1; i <= 2; i++)
          await File(p.join(folder.path, '$i.mp3')).writeAsBytes(mp3(album: 'Dune', track: '$i', seed: i)),
      ];
      final scan = await scanForImport([folder.path]);
      final report = await Importer(repo, store, native: native).run(planImport(scan.files).books, link: true);
      return (report.imported.single, files);
    }

    test('nothing is copied; the paths and bookmarks are kept', () async {
      final (book, originals) = await importLinked();
      final files = await repo.getBookFiles(book.id);
      expect(files.map((f) => f.storageMode), everyElement(StorageMode.linked));
      expect([for (final f in files) store.audioFile(f)!.path], [for (final o in originals) o.absolute.path]);
      expect(files.map((f) => f.bookmark), [for (final o in originals) 'bm:${o.absolute.path}']);
      expect(await store.libraryDir.exists() ? store.libraryDir.listSync() : const [], isEmpty);
    });

    test('removing a linked book never touches the originals', () async {
      final (book, originals) = await importLinked();
      await repo.deleteBook(book.id);
      await store.deleteBookAudio(book.id);
      expect(originals.every((f) => f.existsSync()), isTrue);
    });

    test('a moved file is followed through its bookmark, and the new place saved', () async {
      SharedPreferences.setMockInitialValues({});
      final (book, originals) = await importLinked();
      final movedTo = p.join(tmp.path, 'Elsewhere', '1.mp3');
      await Directory(p.dirname(movedTo)).create();
      await originals.first.rename(movedTo);
      native.moved[originals.first.absolute.path] = movedTo;

      final player = FakePlayer();
      final controller = PlaybackController(
        handler: player,
        repo: repo,
        store: store,
        settings: await Settings.load(),
        native: native,
      );
      addTearDown(controller.dispose);
      await controller.open(book, play: false);

      expect(player.loads.single.$1.files.first.path, movedTo);
      final saved = (await repo.getBookFiles(book.id)).first;
      expect((saved.localPath, saved.bookmark), (movedTo, 'bm:$movedTo'));
    });
  });
}
