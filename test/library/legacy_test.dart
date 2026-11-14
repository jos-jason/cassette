import 'dart:convert';
import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/domain/sorting.dart';
import 'package:cassette/library/casset/casset_import.dart';
import 'package:cassette/library/casset/casset_manifest.dart';
import 'package:cassette/library/legacy/legacy_library.dart';
import 'package:cassette/library/legacy/legacy_migration.dart';
import 'package:cassette/platform/native_files.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'importer_test.dart' show mp3;

const _dune = '6F1C2A4E-9B3D-4C21-8E7F-0A1B2C3D4E5F';
const _lost = '11111111-2222-4333-8444-555555555555';
const _big = 'AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE';
const _jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];
const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 9];

/// Copies with dart:io, and remembers how the old library was finished.
class _FakeNative extends NativeFiles {
  _FakeNative({this.failCopies = false});
  final bool failCopies;
  final finished = <bool>[];

  @override
  Future<void> copyLegacyFile(String from, String to) async {
    if (failCopies) throw const FileSystemException('disk on fire');
    await File(from).copy(to);
  }

  @override
  Future<void> finishLegacyLibrary({required bool archive}) async => finished.add(archive);
}

void main() {
  late Directory tmp;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;
  late Settings settings;

  /// Written by the Swift app's own `Book`, `BookGroup`, `Bookmark` and
  /// `PlaybackPositionStore.Entry` with a plain `JSONEncoder()`, as the
  /// app saves them (generated from the Swift sources, 2026-11-14).
  final fixture = (jsonDecode(File('test/library/fixtures/swift_legacy_library.json').readAsStringSync()) as Map).cast<String, String>();

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('legacy_test');
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('app'));
    store = FileStore(Directory(p.join(tmp.path, 'app')));
    SharedPreferences.setMockInitialValues({});
    settings = await Settings.load();
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  /// The old app's container: Dune's audio and pictures in Documents,
  /// Big Book's audio "in Files" (outside it), Lost Book's nowhere.
  Future<LegacySnapshot> snapshot({int? freeBytes}) async {
    final docs = Directory(p.join(tmp.path, 'Documents'))..createSync();
    final files = Directory(p.join(tmp.path, 'iCloud'))..createSync();
    final dune = File(p.join(docs.path, 'Dune.mp3'))..writeAsBytesSync(mp3(title: 'Dune'));
    final big = File(p.join(files.path, 'Big.m4b'))..writeAsBytesSync(mp3(title: 'Big', seed: 1));
    File(p.join(docs.path, '$_dune.jpg')).writeAsBytesSync(_jpeg);
    File(p.join(docs.path, '${_dune}_cover.jpg')).writeAsBytesSync(_png);
    return LegacySnapshot(
      libraryJson: fixture['library']!,
      groupsJson: fixture['groups'],
      pendingJson: fixture['pending'],
      documents: docs.path,
      audio: {
        _dune: LegacyAudio(path: dune.path, name: 'Dune.mp3', size: dune.lengthSync(), inContainer: true),
        _lost: const LegacyAudio(name: 'Lost.mp3'),
        _big: LegacyAudio(path: big.path, name: 'Big.m4b', size: big.lengthSync()),
      },
      freeBytes: freeBytes,
    );
  }

  test('reads the library the Swift app saved', () async {
    final s = await snapshot();
    final m = LegacyLibrary.convert(s, now: () => DateTime.utc(2026, 11, 14)).manifest;
    expect(m.books.map((b) => b.title), ['Dune / Part "One"', 'Lost Book', 'Big Book']);
    final dune = m.books.first;
    expect(dune.key, _dune);
    expect((dune.subtitle, dune.author, dune.series, dune.bookNumber, dune.genre), ('Book One', 'Frank Herbert', 'Dune', '1', 'Science Fiction'));
    expect(dune.duration, const Duration(microseconds: 900160000));
    expect(dune.customColorHex, '#C8A165');
    expect(dune.boxArtPrompt, 'sand');
    // The pending position is newer than the saved one.
    expect(dune.lastPosition, const Duration(microseconds: 1600750000));
    expect(dune.dateAdded, DateTime.utc(2025, 11, 10, 9, 30));
    expect(dune.listenedAt, DateTime.utc(2025, 11, 10, 11, 30));
    expect(dune.bookmarks.map((b) => (b.id, b.time, b.label, b.colorName, b.note)), [
      ('B0000000-0000-4000-8000-000000000001', const Duration(milliseconds: 61250), 'Gom jabbar', 'red', 'Fear is the mind-killer'),
      ('B0000000-0000-4000-8000-000000000002', const Duration(seconds: 300), 'Arrakis', 'default', ''),
    ]);
    expect(dune.pictures, {CassetPicture.artwork: '$_dune.jpg', CassetPicture.cover: '${_dune}_cover.jpg'});
    expect(dune.files.single.name, 'audio.mp3');
    expect(dune.files.single.originalName, 'Dune.mp3');
    expect(m.books[1].lastPosition, const Duration(seconds: 60));
    // Manual collections only; series ones are made again automatically.
    expect(m.collections.single.name, 'Favourites');
    expect(m.collections.single.bookKeys, [_dune, _lost]);
  });

  test('brings everything in, keeping books whose audio is missing or too big', () async {
    final native = _FakeNative();
    final migration = LegacyMigration(CassetImporter(repo, store), settings, native: native);
    final s = await snapshot(freeBytes: LegacyLibrary.reserveBytes + 10);
    final r = await migration.run(s);

    expect(r.report.imported.map((b) => b.title), ['Dune / Part "One"']);
    expect(r.report.withoutAudio.map((b) => b.title), ['Lost Book', 'Big Book']);
    expect(r.tooBig, ['Big Book']);
    expect(r.report.failed, isEmpty);
    expect(r.finished, isTrue);
    expect(native.finished, [true]);

    final dune = (await repo.getBook(_dune.toLowerCase()))!;
    expect(dune.author, 'Frank Herbert');
    final files = await repo.getBookFiles(dune.id);
    expect(store.audioFile(files.single)!.existsSync(), isTrue);
    expect(files.single.fileName, 'Dune.mp3');
    final progress = (await repo.getProgress(dune.id))!;
    expect(progress.position, const Duration(microseconds: 1600750000));
    expect(progress.listenedAt.toUtc(), DateTime.utc(2025, 11, 10, 11, 30));
    final marks = await repo.watchBookmarks(dune.id).first;
    expect(marks.map((m) => m.id).toSet(), {'b0000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000002'});
    expect((await repo.getArt(dune.id)).map((a) => a.kind).toSet(), {ArtKind.embedded, ArtKind.cover});

    final lost = (await repo.getBook(_lost.toLowerCase()))!;
    expect((await repo.getBookFiles(lost.id)).single.localPath, isNull);
    expect((await repo.getProgress(lost.id))!.position, const Duration(seconds: 60));

    final groups = await repo.watchGroups().first;
    expect(groups.single.name, 'Favourites');
    expect(groups.single.bookIds.toSet(), {dune.id, lost.id});
  });

  test('books sharing audio stay separate, and empty collections come too', () async {
    final s = await snapshot();
    final library = jsonDecode(s.libraryJson) as List<Object?>;
    final copy = Map<String, Object?>.of(library.first! as Map<String, Object?>)
      ..['id'] = 'DDDDDDDD-0000-4000-8000-000000000001'
      ..['title'] = 'Dune again';
    final groups = jsonDecode(s.groupsJson!) as List<Object?>
      ..add({'id': 'C0000000-0000-4000-8000-000000000003', 'name': 'Someday', 'bookIDs': <String>[], 'autoGroupType': 'none'});
    final twin = LegacySnapshot(
      libraryJson: jsonEncode([...library, copy]),
      groupsJson: jsonEncode(groups),
      documents: s.documents,
      audio: {...s.audio, 'DDDDDDDD-0000-4000-8000-000000000001': s.audio[_dune]!},
    );
    final r = await LegacyMigration(CassetImporter(repo, store), settings, native: _FakeNative()).run(twin);
    expect(r.report.imported.map((b) => b.title), ['Dune / Part "One"', 'Big Book', 'Dune again']);
    expect((await repo.watchGroups().first).map((g) => g.name).toSet(), {'Favourites', 'Someday'});
  });

  test('a second run adds nothing', () async {
    final migration = LegacyMigration(CassetImporter(repo, store), settings, native: _FakeNative());
    await migration.run(await snapshot());
    final again = await migration.run(await snapshot());
    expect(again.report.imported, isEmpty);
    expect(again.report.withoutAudio, isEmpty);
    expect(again.report.skipped, hasLength(3));
    expect(await repo.watchBooks().first, hasLength(3));
    expect((await repo.watchGroups().first).single.bookIds, hasLength(2));
  });

  test('errors leave the old library for next time, three times at most', () async {
    final native = _FakeNative(failCopies: true);
    final migration = LegacyMigration(CassetImporter(repo, store), settings, native: native);
    for (var i = 0; i < 3; i++) {
      final r = await migration.run(await snapshot());
      expect(r.report.failed.map((f) => f.$1), ['Dune / Part "One"', 'Big Book']);
      expect(r.finished, i == 2);
    }
    expect(native.finished, [false, false, true]);
    expect(await repo.getBook(_dune.toLowerCase()), isNull);
  });

  test('copies the old settings once', () async {
    final s = LegacySnapshot(
      libraryJson: '[]',
      documents: '',
      settings: {
        'casset_sort_preference': 'author_az',
        'appAppearance': 'light',
        'skipDuration': 15.0,
        'playbackSpeed': 1.25,
        'cassetteMode': 'bold',
        'showCoverOnCassette': false,
        'showChapterTicker': false,
        'useSimpleLibrary': true,
        'colorIntensity': 0.8,
      },
    );
    LegacyMigration.copySettings(settings, s);
    expect(settings.sortOption, BookSortOption.authorAZ);
    expect(settings.appearance, AppAppearance.light);
    expect(settings.skipSeconds, 15);
    expect(settings.playbackSpeed, 1.25);
    expect(settings.cassetteStyle, 'bold');
    expect((settings.showCoverOnCassette, settings.showChapterTicker, settings.useSimpleLibrary), (false, false, true));
    expect(settings.colorIntensity, 0.8);

    settings.skipSeconds = 45;
    LegacyMigration.copySettings(settings, s);
    expect(settings.skipSeconds, 45);
  });

  test('reads what the native side sends', () {
    expect(LegacySnapshot.fromChannel(null), isNull);
    expect(LegacySnapshot.fromChannel({'documents': '/d'}), isNull);
    final s = LegacySnapshot.fromChannel({
      'library': '[]',
      'documents': '/d',
      'audio': <Object?, Object?>{
        _dune: <Object?, Object?>{'path': '/d/x.m4a', 'name': 'x.m4a', 'size': 12, 'inContainer': true},
        _lost: <Object?, Object?>{},
      },
      'settings': <Object?, Object?>{'skipDuration': 30},
      'freeBytes': 99,
    })!;
    expect(s.audio[_dune]!.path, '/d/x.m4a');
    expect(s.audio[_dune]!.inContainer, isTrue);
    expect(s.audio[_lost]!.path, isNull);
    expect(s.settings['skipDuration'], 30);
    expect(s.freeBytes, 99);
  });
}
