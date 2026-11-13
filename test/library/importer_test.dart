import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/library/import_plan.dart';
import 'package:cassette/library/import_scanner.dart';
import 'package:cassette/library/importer.dart';
import 'package:cassette/media/duration.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// MARK: Tiny but valid MP3s

List<int> _syncsafe(int v) => [v >> 21 & 0x7F, v >> 14 & 0x7F, v >> 7 & 0x7F, v & 0x7F];
List<int> _frame(String id, List<int> body) => [...latin1.encode(id), ..._syncsafe(body.length), 0, 0, ...body];
List<int> _text(String id, String v) => _frame(id, [3, ...utf8.encode(v)]);
final _jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 7, 7, 7, 7];

/// An ID3v2.4 tag plus [frames] MPEG-1 Layer III frames at 128 kbps,
/// 44.1 kHz (417 bytes each, 26 ms of audio).
Uint8List mp3({String? album, String? title, String? artist, String? track, bool art = false, int frames = 100, int seed = 0}) {
  final tagFrames = [
    if (album != null) ..._text('TALB', album),
    if (title != null) ..._text('TIT2', title),
    if (artist != null) ..._text('TPE1', artist),
    if (track != null) ..._text('TRCK', track),
    if (art) ..._frame('APIC', [0, ...latin1.encode('image/jpeg'), 0, 3, 0, ..._jpeg]),
  ];
  final audio = <int>[];
  for (var i = 0; i < frames; i++) {
    audio.addAll([0xFF, 0xFB, 0x90, 0x64, ...List.filled(413, (i + seed) & 0xFF)]);
  }
  return Uint8List.fromList([...latin1.encode('ID3'), 4, 0, 0, ..._syncsafe(tagFrames.length), ...tagFrames, ...audio]);
}

void main() {
  late Directory tmp, source;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;
  late Importer importer;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('import_test');
    source = await Directory(p.join(tmp.path, 'source')).create();
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('test'));
    store = FileStore(Directory(p.join(tmp.path, 'app')));
    importer = Importer(repo, store, now: () => DateTime.utc(2026, 11, 12));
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

  Future<ImportPlan> scanAndPlan([List<String>? paths]) async {
    final scan = await scanForImport(paths ?? [source.path]);
    return planImport(scan.files, skipped: scan.skipped);
  }

  test('reads duration and tags of the hand-built MP3', () async {
    final f = await write('x.mp3', mp3(title: 'X', frames: 100));
    expect((await readDuration(f))!.inMilliseconds, closeTo(2606, 2));
  });

  test('imports a folder of tracks as one book with chapters, covers and copies', () async {
    final tracks = [
      for (var i = 1; i <= 3; i++)
        await write('Dune/Dune - Part $i.mp3', mp3(album: 'Dune (Unabridged)', title: 'Dune - Part $i', artist: 'Frank Herbert', track: '$i', art: i == 1, seed: i)),
    ];
    await write('Dune/notes.txt', utf8.encode('ignored'));
    await write('Dune/.hidden.mp3', mp3());

    final plan = await scanAndPlan();
    expect(plan.clusters.single.files, hasLength(3), reason: 'hidden and non-audio files are left out');
    final report = await importer.run(plan.books);
    expect(report.failed, isEmpty);

    final book = report.imported.single;
    expect((book.title, book.author), ('Dune', 'Frank Herbert'));
    expect(book.duration.inMilliseconds, closeTo(3 * 2606, 5));
    expect(book.fingerprint, startsWith('v1m:'));
    expect((await repo.getBook(book.id))!.title, 'Dune');

    final files = await repo.getBookFiles(book.id);
    expect([for (final f in files) f.title], ['Part 1', 'Part 2', 'Part 3']);
    for (final (i, f) in files.indexed) {
      final copy = store.audioFile(f)!;
      expect(p.isWithin(store.libraryDir.path, copy.path), isTrue);
      expect(await copy.readAsBytes(), await tracks[i].readAsBytes());
    }

    final art = await repo.getArt(book.id);
    expect(art.single.kind, ArtKind.embedded);
    expect(await store.artFile(art.single.localPath!).readAsBytes(), _jpeg);
  });

  test('a folder cover is used when the audio has no art', () async {
    await write('Emma/emma.mp3', mp3(album: 'Emma'));
    await write('Emma/Emma Audiobook Cover.png', [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1]);
    final report = await importer.run((await scanAndPlan()).books);
    final art = await repo.getArt(report.imported.single.id);
    expect(art.single.kind, ArtKind.embedded, reason: 'found at import, not a user-chosen cover');
    expect(art.single.localPath, endsWith('.png'));
  });

  test('importing the same audio twice skips it, even in one run', () async {
    final bytes = mp3(album: 'Emma', seed: 9);
    await write('a/emma.mp3', bytes);
    await write('b/emma copy.mp3', bytes);
    final report = await importer.run((await scanAndPlan()).books);
    expect(report.imported, hasLength(1));
    expect(report.skipped.single.reason, SkipReason.duplicate);

    final again = await importer.run((await scanAndPlan()).books);
    expect(again.imported, isEmpty);
    expect(again.skipped, hasLength(2));
  });

  test('Audible and other formats are reported, not imported', () async {
    await write('book.aax', utf8.encode('book....mark....'));
    await write('song.flac', utf8.encode('fLaC'));
    await write('fake.mp3', utf8.encode('this is not audio at all'));
    final plan = await scanAndPlan();
    expect({for (final s in plan.skipped) p.basename(s.path): s.reason}, {
      'book.aax': SkipReason.audible,
      'song.flac': SkipReason.unsupportedFormat,
      'fake.mp3': SkipReason.unreadable,
    });
    expect(plan.books, isEmpty);
  });

  test('a failed copy leaves nothing behind', () async {
    await write('Gone/1.mp3', mp3(album: 'Gone', track: '1', seed: 1));
    final second = await write('Gone/2.mp3', mp3(album: 'Gone', track: '2', seed: 2));
    final plan = await scanAndPlan();
    await second.delete(); // disappears between scanning and importing

    final report = await importer.run(plan.books);
    expect(report.imported, isEmpty);
    expect(report.failed.single.$1, 'Gone');
    expect(await repo.watchBooks().first, isEmpty);
    expect(await store.libraryDir.exists() ? store.libraryDir.listSync() : const [], isEmpty);
  });

  test('picking single files works like a folder of them', () async {
    final a = await write('x/One.mp3', mp3(album: 'One', seed: 1));
    final b = await write('y/Two.mp3', mp3(album: 'Two', seed: 2));
    final report = await importer.run((await scanAndPlan([a.path, b.path])).books);
    expect([for (final x in report.imported) x.title]..sort(), ['One', 'Two']);
  });
}
