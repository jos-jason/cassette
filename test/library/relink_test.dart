import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/library/import_plan.dart';
import 'package:cassette/library/import_scanner.dart';
import 'package:cassette/library/importer.dart';
import 'package:cassette/library/relink.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'importer_test.dart' show mp3;
import 'storage_test.dart' show FakeNativeFiles;

void main() {
  late Directory tmp, source;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;
  late Relinker relinker;
  late AudioChecker checker;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('relink_test');
    source = await Directory(p.join(tmp.path, 'source')).create();
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('test'));
    store = FileStore(Directory(p.join(tmp.path, 'app')));
    relinker = Relinker(repo, store);
    checker = AudioChecker(store);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<File> write(String rel, List<int> bytes) async {
    final f = File(p.join(source.path, rel));
    await f.parent.create(recursive: true);
    return f.writeAsBytes(bytes);
  }

  Future<List<ScannedFile>> scan(List<String> paths) async => (await scanForImport(paths)).files;

  Book book(String id, String title, {Duration duration = Duration.zero, String? fingerprint}) => Book(
        id: id,
        title: title,
        duration: duration,
        dateAdded: DateTime.utc(2026),
        lastInteracted: DateTime.utc(2026),
        fingerprint: fingerprint,
      );

  BookFile file(String bookId, int ordinal, String name, {int size = 0, String? path}) =>
      BookFile(id: '$bookId-$ordinal', bookId: bookId, ordinal: ordinal, fileName: name, sizeBytes: size, localPath: path);

  Future<Map<String, List<BookFile>>> allFiles() => repo.watchAllBookFiles().first;

  test('lengths within 2 % or 30 s match; unknown lengths match anything', () {
    expect(similarLength(const Duration(hours: 10), const Duration(hours: 10, minutes: 11)), isTrue);
    expect(similarLength(const Duration(hours: 10), const Duration(hours: 10, minutes: 13)), isFalse);
    expect(similarLength(const Duration(minutes: 5), const Duration(minutes: 5, seconds: 29)), isTrue);
    expect(similarLength(const Duration(minutes: 5), const Duration(minutes: 6)), isFalse);
    expect(similarLength(Duration.zero, const Duration(hours: 3)), isTrue);
  });

  test('finds the books whose audio is missing', () async {
    final present = await write('present.mp3', mp3(title: 'Present'));
    final gone = await write('gone.mp3', mp3(title: 'Gone'));
    final books = [
      book('a', 'Present'),
      book('b', 'Gone'),
      book('c', 'Never had audio'),
      book('d', 'No files'),
      Book(id: 'e', title: 'On a server', dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026), serverId: 's', serverItemId: 'i',
          audioStatus: AudioStatus.remoteOnly),
      // From another device through sync: no way to fetch its audio yet.
      book('f', 'From the phone').copyWith(audioStatus: AudioStatus.remoteOnly),
    ];
    for (final b in books) {
      await repo.saveBook(b);
    }
    await repo.saveBookFiles('a', [
      BookFile(id: 'a0', bookId: 'a', ordinal: 0, fileName: 'present.mp3', sizeBytes: 1, localPath: present.path, storageMode: StorageMode.linked),
    ]);
    await repo.saveBookFiles('b', [
      BookFile(id: 'b0', bookId: 'b', ordinal: 0, fileName: 'gone.mp3', sizeBytes: 1, localPath: gone.path, storageMode: StorageMode.linked),
    ]);
    await repo.saveBookFiles('c', [file('c', 0, 'c.m4b')]);
    await gone.delete();

    expect(await checker.missing(books, await allFiles()), {'b', 'c', 'd', 'f'});
  });

  group('picked files', () {
    test('a one-file book takes the file picked, or several in play order', () async {
      await write('x.mp3', mp3(title: 'X'));
      await write('Part 10.mp3', mp3(title: 'Part 10', seed: 1));
      await write('Part 2.mp3', mp3(title: 'Part 2', seed: 2));
      final x = await scan([p.join(source.path, 'x.mp3')]);
      expect(orderPicked([file('b', 0, 'old.m4b')], x)!.single.fileName, 'x.mp3');
      final parts = await scan([p.join(source.path, 'Part 10.mp3'), p.join(source.path, 'Part 2.mp3')]);
      expect(orderPicked([file('b', 0, 'old.m4b')], parts)!.map((f) => f.fileName), ['Part 2.mp3', 'Part 10.mp3']);
      expect(orderPicked([file('b', 0, 'old.m4b')], []), isNull);
    });

    test('a book of several files needs them all, matched by name or else in order', () async {
      for (final n in ['a', 'b', 'c']) {
        await write('$n.mp3', mp3(title: n, seed: n.codeUnitAt(0)));
      }
      final picked = await scan([source.path]);
      final byName = [file('k', 0, 'c.mp3'), file('k', 1, 'a.mp3'), file('k', 2, 'B.MP3')];
      expect(orderPicked(byName, picked)!.map((f) => f.fileName), ['c.mp3', 'a.mp3', 'b.mp3']);
      final renamed = [file('k', 0, 'one.mp3'), file('k', 1, 'two.mp3'), file('k', 2, 'three.mp3')];
      expect(orderPicked(renamed, picked)!.map((f) => f.fileName), ['a.mp3', 'b.mp3', 'c.mp3']);
      expect(orderPicked(renamed.take(2).toList(), picked), isNull);
    });

    test('a file of a quite different length is doubted, unless its fingerprint matches', () async {
      final f = await write('x.mp3', mp3(title: 'X'));
      final picked = await scan([f.path]);
      final fp = await bookFingerprint([f]);
      expect(checkRelink(book('b', 'X', duration: const Duration(hours: 9)), picked), RelinkDoubt.differentLength);
      expect(checkRelink(book('b', 'X', duration: const Duration(hours: 9), fingerprint: fp), picked, fingerprint: fp), RelinkDoubt.none);
      expect(checkRelink(book('b', 'X', duration: const Duration(seconds: 3)), picked), RelinkDoubt.none);
      // A migrated book with no known length can't be checked.
      expect(checkRelink(book('b', 'X'), picked), RelinkDoubt.none);
    });
  });

  group('a folder', () {
    test('matches by file name and size, by title and length, and a folder of tracks by album', () async {
      final named = await write('deep/down/Dune.m4b.mp3', mp3(title: 'Something else', seed: 1));
      await write('Hobbit (other).mp3', mp3(title: 'The Hobbit: There and Back Again', seed: 2));
      await write('Hobbit, The.mp3', mp3(title: 'The Hobbit', seed: 3));
      for (var i = 1; i <= 3; i++) {
        await write('Mort/Track $i.mp3', mp3(album: 'Mort', title: 'Chapter $i', track: '$i', seed: 10 + i));
      }
      await write('Unrelated.mp3', mp3(title: 'Unrelated', seed: 20));
      final found = await scan([source.path]);
      final missing = [
        MissingBook(book('dune', 'Dune'), [file('dune', 0, 'Dune.m4b.mp3', size: await named.length())]),
        MissingBook(book('hobbit', 'The Hobbit', duration: const Duration(seconds: 3)), const []),
        MissingBook(book('mort', 'Mort!', duration: const Duration(seconds: 8)), [file('mort', 0, 'mort.m4b')]),
        // No length known and no matching name: left alone.
        MissingBook(book('unrelated', 'Unrelated'), [file('unrelated', 0, 'u.m4b')]),
      ];
      final matches = matchFolder(missing, found);
      expect(matches.keys.toSet(), {'dune', 'hobbit', 'mort'});
      expect(matches['dune']!.single.path, named.path);
      expect(matches['hobbit']!.single.fileName, 'Hobbit, The.mp3');
      expect(matches['mort']!.map((f) => f.fileName), ['Track 1.mp3', 'Track 2.mp3', 'Track 3.mp3']);
    });

    test('leaves out unclear matches: two candidates, or a file two books want', () async {
      await write('a/Emma.mp3', mp3(title: 'Emma', seed: 1));
      await write('b/Emma.mp3', mp3(title: 'Emma', seed: 2));
      await write('Persuasion.mp3', mp3(title: 'Persuasion', seed: 3));
      final found = await scan([source.path]);
      const short = Duration(seconds: 3);
      final matches = matchFolder([
        MissingBook(book('emma', 'Emma', duration: short), const []),
        MissingBook(book('p1', 'Persuasion', duration: short), const []),
        MissingBook(book('p2', 'Persuasion', duration: short), const []),
      ], found);
      expect(matches, isEmpty);
    });
  });

  test('an import is paired with the missing book it is the audio of', () async {
    await write('Dune.mp3', mp3(title: 'Dune', seed: 1));
    await write('kept.mp3', mp3(title: 'Something', seed: 2));
    await write('New Book.mp3', mp3(title: 'New Book', seed: 3));
    final scanned = await scan([source.path]);
    final proposed = planImport(scanned).books;
    final kept = scanned.firstWhere((f) => f.fileName == 'kept.mp3');
    final pairs = matchImports(proposed, [
      MissingBook(book('dune', 'DUNE', duration: const Duration(seconds: 2)), const []),
      MissingBook(book('kept', 'Renamed'), [file('kept', 0, 'kept.mp3', size: kept.sizeBytes)]),
      // Same title, but no length to check it by.
      MissingBook(book('new', 'New Book'), const []),
    ]);
    expect({for (final e in pairs.entries) e.key.title: e.value.book.id}, {'Dune': 'dune', 'Something': 'kept'});
  });

  group('relinking', () {
    test('a migrated book gets its file and keeps everything else', () async {
      final f = await write('Short Story.mp3', mp3(title: 'Short Story', art: true));
      await repo.saveBook(book('s', 'Short Story').copyWith(author: 'Someone', customColorHex: () => '#C8A165'));
      await repo.saveBookFiles('s', [file('s', 0, 'Short Story.m4a')]);
      await repo.saveProgress(Progress(bookId: 's', position: const Duration(seconds: 1), listenedAt: DateTime.utc(2026, 11)));
      await repo.saveBookmark(const Bookmark(id: 'bm', bookId: 's', time: Duration(milliseconds: 500), label: 'Here', note: 'A note'));
      await repo.saveGroup('g', 'Favourites');
      await repo.addToGroup('g', 's');
      expect(await checker.missing([book('s', '')], await allFiles()), {'s'});

      final picked = await scan([f.path]);
      final updated = await relinker.relink((await repo.getBook('s'))!, picked);

      expect(await checker.missing([updated], await allFiles()), isEmpty);
      final files = await repo.getBookFiles('s');
      expect(files.single.id, 's-0', reason: 'the file record is kept');
      expect(files.single.storageMode, StorageMode.managed);
      expect(store.audioFile(files.single)!.readAsBytesSync(), f.readAsBytesSync());
      final saved = (await repo.getBook('s'))!;
      expect(saved.author, 'Someone');
      expect(saved.customColorHex, '#C8A165');
      expect(saved.duration.inMilliseconds, picked.single.duration.inMilliseconds);
      expect(saved.fingerprint, await bookFingerprint([f]));
      expect((await repo.getProgress('s'))!.position, const Duration(seconds: 1));
      expect((await repo.watchBookmarks('s').first).single.note, 'A note');
      expect((await repo.watchGroups().first).single.bookIds, ['s']);
      expect((await repo.getArt('s')).single.kind, ArtKind.embedded);
      // Importing the same file again now finds it in the library.
      expect(await repo.findByFingerprint(saved.fingerprint!), isNotNull);
    });

    test('a book that already has a cover keeps it', () async {
      final f = await write('x.mp3', mp3(title: 'X', art: true));
      await repo.saveBook(book('x', 'X'));
      await repo.saveArt(const BookArt(bookId: 'x', kind: ArtKind.cover, sha256: 'abc', localPath: 'abc.jpg'));
      await relinker.relink(book('x', 'X'), await scan([f.path]));
      expect((await repo.getArt('x')).map((a) => a.kind), [ArtKind.cover]);
    });

    test('a failed copy leaves the book as it was', () async {
      final a = await write('a.mp3', mp3(title: 'A', seed: 1));
      final b = await write('b.mp3', mp3(title: 'B', seed: 2));
      await repo.saveBook(book('k', 'K'));
      await repo.saveBookFiles('k', [file('k', 0, 'a.mp3'), file('k', 1, 'b.mp3')]);
      final picked = await scan([a.path, b.path]);
      await b.delete();
      await expectLater(relinker.relink(book('k', 'K'), picked), throwsA(isA<FileSystemException>()));
      expect((await repo.getBookFiles('k')).map((f) => f.localPath), [null, null]);
      final dir = Directory(p.join(store.libraryDir.path, 'k'));
      expect(dir.existsSync() ? dir.listSync() : const [], isEmpty, reason: 'no copies left behind');
      expect((await repo.getBook('k'))!.fingerprint, isNull);
    });

    test('a book of several files relinked to one file drops the old copies', () async {
      final parts = [for (var i = 0; i < 3; i++) await write('p$i.mp3', mp3(title: 'P$i', seed: i))];
      final whole = await write('whole.mp3', mp3(title: 'Whole', frames: 300, seed: 9));
      final report = await Importer(repo, store).run(planImport(await scan([for (final f in parts) f.path])).books);
      final imported = report.imported.single;
      expect(await repo.getBookFiles(imported.id), hasLength(3));

      final updated = await relinker.relink(imported, await scan([whole.path]));
      expect(updated.duration.inSeconds, 7);
      final after = await repo.getBookFiles(imported.id);
      expect(after.single.fileName, 'whole.mp3');
      final left = Directory(p.join(store.libraryDir.path, imported.id)).listSync().map((e) => p.basename(e.path));
      expect(left, ['01 whole.mp3']);
    });

    test('linking in place keeps the path and makes no copy', () async {
      final f = await write('x.mp3', mp3(title: 'X'));
      await repo.saveBook(book('x', 'X'));
      await Relinker(repo, store, native: FakeNativeFiles()).relink(book('x', 'X'), await scan([f.path]), link: true);
      final saved = (await repo.getBookFiles('x')).single;
      expect(saved.storageMode, StorageMode.linked);
      expect(saved.localPath, f.absolute.path);
      expect(saved.bookmark, 'bm:${f.absolute.path}');
      expect(Directory(p.join(store.libraryDir.path, 'x')).existsSync(), isFalse);
    });
  });
}
