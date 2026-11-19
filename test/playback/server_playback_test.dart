import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/playback/playback_controller.dart';
import 'package:cassette/playback/server_playback.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show FakePlayer, sec;

/// A server with one book of two 60 s files, that remembers what it's told.
class FakeServer implements ServerPlayback {
  ServerPlace? serverPlace;
  final serverBookmarks = <(Duration, String)>[];
  final syncs = <(Duration position, Duration listened, bool close)>[];
  final calls = <String>[];
  var opens = 0;
  var reachable = true;

  void _check() {
    if (!reachable) throw const SocketException('off');
  }

  @override
  Future<ServerListening> open(Book book) async {
    _check();
    opens++;
    return ServerListening(
      sessionId: 'session-$opens',
      streams: [Uri.parse('http://server/public/session/session-$opens/track/1'), Uri.parse('http://server/public/session/session-$opens/track/2')],
      fileDurations: [sec(60), sec(60)],
      chapters: [Chapter(title: 'One', start: Duration.zero), Chapter(title: 'Two', start: sec(60))],
      place: serverPlace,
    );
  }

  @override
  Future<void> sync(Book book, ServerListening session, {required Duration position, required Duration listened, bool close = false}) async {
    _check();
    syncs.add((position, listened, close));
  }

  final saved = <(Duration, DateTime)>[];
  var waitingSent = 0;

  @override
  Future<void> savePlace(Book book, Duration position, {required DateTime at}) async => saved.add((position, at));

  @override
  Future<void> sendWaitingPlaces() async => waitingSent++;

  @override
  Future<ServerPlace?> place(Book book) async {
    _check();
    return serverPlace;
  }

  @override
  Future<List<(Duration, String)>> bookmarks(Book book) async => serverBookmarks;

  @override
  Future<void> addBookmark(Book book, Bookmark b) async => calls.add('add ${b.time.inSeconds} ${b.label}');
  @override
  Future<void> renameBookmark(Book book, Bookmark b) async => calls.add('rename ${b.time.inSeconds} ${b.label}');
  @override
  Future<void> deleteBookmark(Book book, Bookmark b) async => calls.add('delete ${b.time.inSeconds}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FakePlayer player;
  late FakeServer server;
  late PlaybackController controller;
  late DateTime now;

  final book = Book(
    id: 'b',
    title: 'Two Tides',
    dateAdded: DateTime.utc(2026),
    lastInteracted: DateTime.utc(2026),
    audioStatus: AudioStatus.remoteOnly,
    serverId: 's',
    serverItemId: 'item',
  );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('server_playback');
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('test'));
    SharedPreferences.setMockInitialValues({});
    player = FakePlayer();
    server = FakeServer();
    now = DateTime.utc(2026, 11, 18, 12);
    controller = PlaybackController(
      handler: player,
      repo: repo,
      store: FileStore(Directory(p.join(tmp.path, 'app'))),
      settings: Settings(await SharedPreferences.getInstance()),
      now: () => now,
      server: server,
      serverSyncInterval: const Duration(milliseconds: 50),
    );
    await repo.saveBook(book);
  });
  tearDown(() async {
    await controller.dispose();
    await db.close();
    await tmp.delete(recursive: true);
  });

  test('a server book streams its session\'s files, with its chapters, from the server\'s place', () async {
    server.serverPlace = ServerPlace(sec(75), DateTime.utc(2026, 11, 18, 11));
    await controller.open(book, play: false);
    final (loaded, start) = player.loads.single;
    expect(loaded.streams!.map((u) => u.path), ['/public/session/session-1/track/1', '/public/session/session-1/track/2']);
    expect(loaded.fileDurations, [sec(60), sec(60)]);
    expect(start, sec(75));
    expect(controller.chapters.value.map((c) => c.title), ['One', 'Two']);
    expect(player.shownChapters.last, 'Two');
  });

  test('a place saved here after the server\'s wins', () async {
    server.serverPlace = ServerPlace(sec(75), DateTime.utc(2026, 11, 18, 10));
    await repo.saveProgress(Progress(bookId: 'b', position: sec(20), listenedAt: DateTime.utc(2026, 11, 18, 11)));
    await controller.open(book, play: false);
    expect(player.loads.single.$2, sec(20));
  });

  test('the place and listening time go to the server while playing, on pause, and when another book opens', () async {
    await controller.open(book, play: false);
    await controller.togglePlay();
    now = now.add(sec(10));
    player.advance(sec(10));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(server.syncs.first, (sec(10), sec(10), false));

    now = now.add(sec(5));
    player.advance(sec(5));
    await controller.togglePlay(); // pause
    await Future<void>.delayed(Duration.zero);
    expect(server.syncs.last, (sec(15), sec(5), false));

    // Opening a book on the device closes the server session.
    final local = Book(id: 'local', title: 'Local', dateAdded: now, lastInteracted: now);
    await repo.saveBook(local);
    await expectLater(controller.open(local, play: false), throwsA(anything)); // it has no files
    expect(server.syncs.last.$3, isTrue, reason: 'closed');
  });

  test('syncing starts even when the player already counted as playing (the last book ran out)', () async {
    player.playing = true; // finished the previous book; no change will be reported
    await controller.open(book, play: true);
    now = now.add(sec(10));
    player.advance(sec(10));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(server.syncs, isNotEmpty);
    expect(server.syncs.first.$1, sec(10));
  });

  test('when the server can\'t be reached, the listening time waits for the next sync', () async {
    await controller.open(book, play: false);
    await controller.togglePlay();
    server.reachable = false;
    now = now.add(sec(30));
    player.advance(sec(30));
    await controller.togglePlay();
    await Future<void>.delayed(Duration.zero);
    expect(server.syncs, isEmpty);
    server.reachable = true;
    await controller.togglePlay();
    now = now.add(sec(10));
    player.advance(sec(10));
    await controller.togglePlay();
    await Future<void>.delayed(Duration.zero);
    expect(server.syncs.last, (sec(40), sec(40), false));
  });

  test('after a long pause, a new session is opened at the same place before playing', () async {
    await controller.open(book, play: false);
    await player.seek(sec(42));
    now = now.add(const Duration(hours: 2));
    await controller.togglePlay();
    expect(server.opens, 2);
    expect(player.loads.last.$1.streams!.first.path, contains('session-2'));
    expect(player.loads.last.$2, sec(42));
    expect(player.playing, isTrue);
  });

  test('play from the lock screen after a long pause renews the session too', () async {
    await controller.open(book, play: false);
    await player.seek(sec(42));
    now = now.add(const Duration(hours: 2));
    await player.play(); // as the lock screen does, not through the controller
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(server.opens, 2);
    expect(player.loads.last.$2, sec(42));
    expect(player.playing, isTrue);
  });

  test('a newer place from elsewhere is offered while paused, and taken only when asked', () async {
    await controller.open(book, play: false);
    now = now.add(const Duration(minutes: 5));
    server.serverPlace = ServerPlace(sec(100), now);
    await controller.checkServerPlace();
    expect(controller.serverPlace.value, sec(100));
    expect(player.position, Duration.zero, reason: 'not yanked');
    await controller.jumpToServerPlace();
    expect(player.position, sec(100));
    expect(controller.serverPlace.value, isNull);

    // An older or nearby place isn't offered.
    server.serverPlace = ServerPlace(sec(110), now);
    await controller.checkServerPlace();
    expect(controller.serverPlace.value, isNull);
  });

  test('the server\'s bookmarks come in, and changes here go to the server', () async {
    server.serverBookmarks.addAll([(sec(3), 'Tide turns'), (sec(50), '')]);
    await repo.saveBookmark(Bookmark(id: 'mine', bookId: 'b', time: const Duration(milliseconds: 3400), label: 'Already here'));
    await controller.open(book, play: false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final marks = await repo.watchBookmarks('b').first;
    expect(marks.map((m) => m.label), ['Already here', '0:50'], reason: 'the same second isn\'t added twice');

    final added = await controller.addBookmark(label: 'New', at: sec(70));
    await controller.updateBookmark(added!.copyWith(label: 'Renamed', color: BookmarkColor.values.last));
    await controller.deleteBookmark(added);
    await Future<void>.delayed(Duration.zero);
    expect(server.calls, ['add 70 New', 'rename 70 Renamed', 'delete 70']);
  });

  group('a downloaded server book', () {
    late Book downloaded;
    setUp(() async {
      downloaded = book.copyWith(audioStatus: AudioStatus.local);
      await repo.saveBook(downloaded);
      final store = FileStore(Directory(p.join(tmp.path, 'app')));
      final rel = store.managedPath('b', 0, 'Part 01.m4a');
      await store.managedFile(rel).create(recursive: true);
      await store.managedFile(rel).writeAsBytes([1, 2, 3]);
      await repo.saveBookFiles('b', [BookFile(id: 'f', bookId: 'b', ordinal: 0, fileName: 'Part 01.m4a', sizeBytes: 3, duration: sec(120), localPath: rel)]);
    });

    test('plays from its file, from the server\'s newer place, and sends its place on pause', () async {
      server.serverPlace = ServerPlace(sec(50), now);
      await repo.saveProgress(Progress(bookId: 'b', position: sec(10), listenedAt: now.subtract(const Duration(hours: 1))));
      await controller.open(downloaded, play: false);
      final (loaded, start) = player.loads.single;
      expect(loaded.streams, isNull);
      expect(loaded.files.single.path, endsWith('01 Part 01.m4a'));
      expect(start, sec(50));
      expect(server.opens, 0, reason: 'no session for a download');
      expect(server.waitingSent, 1);

      await controller.togglePlay();
      now = now.add(sec(5));
      player.advance(sec(5));
      await controller.togglePlay();
      await Future<void>.delayed(Duration.zero);
      expect(server.saved.last.$1, sec(55));
    });

    test('offline, it plays from this device\'s place', () async {
      server.reachable = false;
      server.serverPlace = ServerPlace(sec(50), now);
      await repo.saveProgress(Progress(bookId: 'b', position: sec(10), listenedAt: now.subtract(const Duration(hours: 1))));
      await controller.open(downloaded, play: false);
      expect(player.loads.single.$2, sec(10));
    });

    test('when its files are gone, it streams again', () async {
      await FileStore(Directory(p.join(tmp.path, 'app'))).deleteBookAudio('b');
      await controller.open(downloaded, play: false);
      expect(player.loads.single.$1.streams, isNotNull);
      expect((await repo.getBook('b'))!.audioStatus, AudioStatus.remoteOnly);
    });
  });
}
