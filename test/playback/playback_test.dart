import 'dart:async';
import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/playback/audio_handler.dart';
import 'package:cassette/playback/book_timeline.dart';
import 'package:cassette/playback/playback_controller.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Duration sec(int n) => Duration(seconds: n);

class FakePlayer implements BookPlayer {
  final _playing = StreamController<bool>.broadcast();
  final _changes = StreamController<Object?>.broadcast();
  final loads = <(PlayableBook, Duration)>[];
  @override
  double speed = 1;

  @override
  String? currentBookId;
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;

  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<Object?> get changes => _changes.stream;

  @override
  Future<Duration?> load(PlayableBook book, {Duration startAt = Duration.zero}) async {
    loads.add((book, startAt));
    currentBookId = book.id;
    position = startAt;
    return null;
  }

  @override
  Future<void> play() async => _playing.add(playing = true);
  @override
  Future<void> pause() async => _playing.add(playing = false);
  @override
  Future<void> stop() async {
    await pause();
    currentBookId = null;
  }

  @override
  Future<void> seek(Duration to) async {
    position = to;
    _changes.add(null);
  }

  @override
  Future<void> fastForward() => seek(position + sec(30));
  @override
  Future<void> rewind() => seek(position - sec(30));
  @override
  Future<void> setSpeed(double v) async => speed = v;

  /// Moves playback along by [d] of book time, as if it had played.
  void advance(Duration d) => position += d;

  @override
  Duration skipInterval = const Duration(seconds: 30);

  final shownChapters = <String?>[];
  @override
  void showChapter(String? chapter) {
    if (shownChapters.isEmpty || shownChapters.last != chapter) shownChapters.add(chapter);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BookTimeline', () {
    final t = BookTimeline([sec(10), sec(20), sec(30)]);

    test('total and starts', () {
      expect(t.total, sec(60));
      expect([t.startOf(0), t.startOf(1), t.startOf(2)], [Duration.zero, sec(10), sec(30)]);
    });

    test('book position to file and back', () {
      expect(t.toFile(sec(5)), (0, sec(5)));
      expect(t.toFile(sec(10)), (1, Duration.zero), reason: 'a boundary is the start of the next file');
      expect(t.toFile(sec(45)), (2, sec(15)));
      expect(t.toBook(2, sec(15)), sec(45));
    });

    test('clamps to the book', () {
      expect(t.toFile(sec(-1)), (0, Duration.zero));
      expect(t.toFile(sec(99)), (2, sec(30)));
    });

    test('a single file of unknown length passes positions through', () {
      final one = BookTimeline([Duration.zero]);
      expect(one.toFile(sec(5000)), (0, sec(5000)));
      expect(one.toBook(0, sec(7)), sec(7));
    });
  });

  group('PlaybackController', () {
    late Directory tmp;
    late CassetteDatabase db;
    late LibraryRepository repo;
    late FileStore store;
    late Settings settings;
    late FakePlayer player;
    late PlaybackController controller;
    var now = DateTime.utc(2026, 11, 12, 9);

    Future<Book> addBook(String id, List<Duration> lengths) async {
      final book = Book(id: id, title: 'Book $id', author: 'A', duration: lengths.fold(Duration.zero, (a, b) => a + b),
          dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026));
      await repo.saveBook(book);
      final files = <BookFile>[];
      for (final (i, d) in lengths.indexed) {
        final rel = p.join(id, '$i.mp3');
        final f = File(p.join(store.libraryDir.path, rel));
        await f.parent.create(recursive: true);
        await f.writeAsBytes([1, 2, 3]);
        files.add(BookFile(id: '$id-$i', bookId: id, ordinal: i, fileName: '$i.mp3', sizeBytes: 3, duration: d, localPath: rel));
      }
      await repo.saveBookFiles(id, files);
      return book;
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tmp = await Directory.systemTemp.createTemp('playback_test');
      db = CassetteDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db, SyncClock('test'));
      store = FileStore(tmp);
      settings = await Settings.load();
      settings.playbackSpeed = 1.5;
      player = FakePlayer();
      controller = PlaybackController(
        handler: player,
        repo: repo,
        store: store,
        settings: settings,
        now: () => now,
        saveInterval: const Duration(milliseconds: 40),
      );
    });
    tearDown(() async {
      await controller.dispose();
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('opens a multi-file book at its saved position, at the saved speed', () async {
      final book = await addBook('b', [sec(10), sec(20)]);
      await repo.saveProgress(Progress(bookId: 'b', position: sec(15), listenedAt: now));
      await controller.open(book);

      final (loaded, startAt) = player.loads.single;
      expect(loaded.files.map((f) => p.basename(f.path)), ['0.mp3', '1.mp3']);
      expect(loaded.fileDurations, [sec(10), sec(20)]);
      expect(startAt, sec(15));
      expect(player.speed, 1.5);
      expect(player.playing, isTrue);
      expect(settings.lastBookId, 'b');
      expect((await repo.getBook('b'))!.lastInteracted.isAtSameMomentAs(now), isTrue, reason: 'playing makes a book recent');
    });

    test('a finished book starts again from the top', () async {
      final book = await addBook('b', [sec(10)]);
      await repo.saveProgress(Progress(bookId: 'b', position: sec(10), listenedAt: now));
      await controller.open(book);
      expect(player.loads.single.$2, Duration.zero);
    });

    test('saves while playing, on pause and after a seek', () async {
      final book = await addBook('b', [sec(100)]);
      await controller.open(book);
      player.position = sec(7);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect((await repo.getProgress('b'))!.position, sec(7), reason: 'periodic save while playing');

      player.position = sec(9);
      await controller.togglePlay();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((await repo.getProgress('b'))!.position, sec(9), reason: 'saved on pause');

      await controller.skipForward();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect((await repo.getProgress('b'))!.position, sec(39), reason: 'saved shortly after a seek while paused');
    });

    test('only the latest position waits in the change log', () async {
      final book = await addBook('b', [sec(100)]);
      await controller.open(book, play: false);
      for (final t in [5, 10, 15]) {
        player.position = sec(t);
        await controller.saveNow();
      }
      final entries = await (db.select(db.changeLog)..where((c) => c.entity.equals('progress'))).get();
      expect(entries, hasLength(1));
      expect(entries.single.payload, contains('"positionMs":15000'));
    });

    test('switching books saves the one being left', () async {
      final a = await addBook('a', [sec(100)]);
      final b = await addBook('b', [sec(100)]);
      await controller.open(a);
      player.position = sec(42);
      await controller.open(b);
      expect((await repo.getProgress('a'))!.position, sec(42));
      expect(controller.currentBook!.id, 'b');
    });

    test('a book whose audio is missing can\'t be opened', () async {
      final book = await addBook('b', [sec(10)]);
      await store.deleteBookAudio('b');
      expect(() => controller.open(book), throwsA(isA<BookUnavailableException>()));
    });

    test('chapters: one per file for a multi-file book, and next/previous move between them', () async {
      final book = await addBook('b', [sec(60), sec(60), sec(60)]);
      await controller.open(book, play: false);
      await Future<void>.delayed(const Duration(milliseconds: 50)); // chapters load in the background
      expect(controller.chapters.value.map((c) => c.start), [Duration.zero, sec(60), sec(120)]);

      player.position = sec(70);
      await controller.nextChapter();
      expect(player.position, sec(120));
      await controller.previousChapter();
      expect(player.position, sec(60), reason: 'chapter 3 has only just started, so previous goes to chapter 2');
    });

    test('the sleep timer pauses playback, and can be cancelled', () async {
      final book = await addBook('b', [sec(100)]);
      await controller.open(book);
      controller.startSleepTimer(const Duration(milliseconds: 60));
      expect(controller.sleepAt.value, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(player.playing, isFalse);
      expect(controller.sleepAt.value, isNull);

      await controller.togglePlay();
      controller.startSleepTimer(const Duration(milliseconds: 60));
      controller.cancelSleepTimer();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(player.playing, isTrue);
    });

    test('speed and skip changes are saved and reach the player', () async {
      final book = await addBook('b', [sec(100)]);
      await controller.open(book);
      await controller.setSpeed(2.5);
      controller.setSkipSeconds(15);
      expect((player.speed, settings.playbackSpeed), (2.5, 2.5));
      expect((player.skipInterval, settings.skipSeconds), (sec(15), 15));
    });

    test('a bookmark is placed where the book is, labelled with the time when no label is given', () async {
      final book = await addBook('b', [sec(4000)]);
      await controller.open(book, play: false);
      player.position = const Duration(hours: 1, minutes: 2, seconds: 3);
      await controller.addBookmark(color: BookmarkColor.blue, note: '  a thought  ');
      await controller.addBookmark(label: 'Earlier', at: sec(10));
      final marks = await repo.watchBookmarks('b').first;
      expect([for (final m in marks) (m.label, m.time)], [('Earlier', sec(10)), ('1:02:03', const Duration(hours: 1, minutes: 2, seconds: 3))],
          reason: 'listed by time');
      expect((marks.last.color, marks.last.note), (BookmarkColor.blue, 'a thought'));
    });

    test('the lock screen shows the chapter, and follows it across a boundary while playing', () async {
      final book = await addBook('b', [sec(60), sec(60)]);
      await repo.saveBookFiles('b', [
        for (final f in await repo.getBookFiles('b')) BookFile(
          id: f.id, bookId: f.bookId, ordinal: f.ordinal, fileName: f.fileName, sizeBytes: f.sizeBytes,
          duration: f.duration, localPath: f.localPath, title: 'Part ${f.ordinal + 1}'),
      ]);
      await repo.saveProgress(Progress(bookId: 'b', position: const Duration(milliseconds: 59900), listenedAt: now));
      await controller.open(book);
      await Future<void>.delayed(const Duration(milliseconds: 50)); // chapters load
      expect(player.shownChapters.last, 'Part 1');

      // Playback crosses into part 2; the one timer set for the boundary
      // (0.1 s away, plus a margin) picks it up without any seek.
      player.advance(sec(1));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(player.shownChapters.last, 'Part 2');

      await controller.seek(sec(5));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(player.shownChapters.last, 'Part 1', reason: 'seeks update it straight away');
    });

    test('restoreLast reopens the last book paused, and forgets a removed one', () async {
      final book = await addBook('b', [sec(100)]);
      await repo.saveProgress(Progress(bookId: 'b', position: sec(50), listenedAt: now));
      settings.lastBookId = 'b';
      await controller.restoreLast();
      expect(player.loads.single.$2, sec(50));
      expect(player.playing, isFalse);

      await controller.closeIfCurrent(book.id);
      expect(controller.currentBook, isNull);
      expect(settings.lastBookId, isNull);
    });
  });
}
