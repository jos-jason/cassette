import 'dart:convert';
import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/platform/siri.dart';
import 'package:cassette/playback/playback_controller.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show FakePlayer, sec;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cassette/siri');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tmp;
  late CassetteDatabase db;
  late LibraryRepository repo;
  late FileStore store;
  late FakePlayer player;
  late PlaybackController controller;
  late SiriBridge bridge;
  late List<List<Object?>> lists;
  Object? waiting;

  Future<void> addBook(String id, {int day = 1, AudioStatus status = AudioStatus.local, int? at}) async {
    await repo.saveBook(Book(id: id, title: 'Book $id', author: 'A', duration: sec(100),
        dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026, 1, day), audioStatus: status));
    final rel = p.join(id, '0.mp3');
    final f = File(p.join(store.libraryDir.path, rel));
    await f.parent.create(recursive: true);
    await f.writeAsBytes([1, 2, 3]);
    await repo.saveBookFiles(id, [BookFile(id: '$id-0', bookId: id, ordinal: 0, fileName: '0.mp3', sizeBytes: 3, duration: sec(100), localPath: rel)]);
    if (at != null) await repo.saveProgress(Progress(bookId: id, position: sec(at), listenedAt: DateTime.utc(2026, 1, day)));
  }

  /// What Swift does when an intent runs while the app is up.
  Future<void> ask(Map<String, Object?> command) => messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall('command', command)),
    (_) {},
  );

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('siri_test');
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('test'));
    store = FileStore(tmp);
    player = FakePlayer();
    controller = PlaybackController(handler: player, repo: repo, store: store, settings: await Settings.load());
    bridge = SiriBridge(controller: controller, repo: repo);
    lists = [];
    waiting = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return waiting;
      if (call.method == 'setBooks') lists.add(jsonDecode((call.arguments as Map)['books'] as String) as List<Object?>);
      return null;
    });
  });
  tearDown(() async {
    await bridge.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await controller.dispose();
    await db.close();
    await tmp.delete(recursive: true);
  });

  test('offers the books that can play here, most recent first, once per change', () async {
    await addBook('old', day: 1);
    await addBook('new', day: 3);
    await addBook('elsewhere', day: 5, status: AudioStatus.remoteOnly);
    await bridge.start();
    await settle();
    expect(lists.last.map((b) => (b as Map)['id']), ['new', 'old']);

    final sent = lists.length;
    await repo.updateBook('old', (b) => b.copyWith(genre: 'Sea stories'));
    await settle();
    expect(lists.length, sent, reason: 'nothing Siri shows changed');
    await repo.updateBook('old', (b) => b.copyWith(title: 'Renamed'));
    await settle();
    expect((lists.last.last as Map)['title'], 'Renamed');
  });

  test('plays the book asked for, whatever the case of its ID', () async {
    await addBook('ab-cd', at: 12);
    await bridge.start();
    await ask({'action': 'play', 'id': 'AB-CD'});
    expect(player.currentBookId, 'ab-cd');
    expect(player.playing, isTrue);
    expect(player.position, sec(12));
  });

  test('carries out what was waiting when the app was opened by Siri', () async {
    await addBook('a', day: 1, at: 7);
    await addBook('unstarted', day: 9);
    waiting = {'action': 'resume'};
    await bridge.start();
    expect(player.currentBookId, 'a', reason: 'the most recent book that was started');
    expect(player.playing, isTrue);
  });

  test('pauses, resumes the loaded book, and skips', () async {
    await addBook('a', at: 50);
    await bridge.start();
    await ask({'action': 'resume'});
    await ask({'action': 'pause'});
    expect(player.playing, isFalse);
    await ask({'action': 'pause'});
    expect(player.playing, isFalse, reason: 'pause never starts it');
    await ask({'action': 'resume'});
    expect(player.playing, isTrue);
    expect(player.loads.length, 1);

    await ask({'action': 'skipForward', 'seconds': 10});
    expect(player.position, sec(60));
    await ask({'action': 'skipBackward'});
    expect(player.position, sec(30), reason: "no number: the app's own skip");
    await ask({'action': 'skipBackward', 'seconds': 500});
    expect(player.position, Duration.zero);
  });

  test('does nothing with no book loaded or a book that has gone', () async {
    await bridge.start();
    await ask({'action': 'skipForward', 'seconds': 10});
    await ask({'action': 'resume'});
    await ask({'action': 'play', 'id': 'nope'});
    expect(player.loads, isEmpty);
    expect(player.playing, isFalse);
  });
}
