import 'dart:async';
import 'dart:io';

import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/playback/playback_controller.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../playback/playback_test.dart' show FakePlayer;
import 'sync_harness.dart';

/// "Jump to 4:12:30? From your iPhone" (plan §3): a newer place from
/// another device is offered, never taken by itself.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late MemorySyncBackend backend;
  late Device phone, mac;
  late FakePlayer player;
  late PlaybackController controller;
  late StreamSubscription<Object?> offers;
  var time = DateTime.utc(2026, 11, 20, 9);
  Duration min(int n) => Duration(minutes: n);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('place_offer');
    backend = MemorySyncBackend();
    time = DateTime.utc(2026, 11, 20, 9);
    phone = Device('phone', backend, now: () => time);
    mac = Device('mac', backend, now: () => time);
    await phone.repo.nameThisDevice('iPhone');
    await mac.repo.nameThisDevice('Mac');

    // The same book, with its audio, on the Mac.
    final store = FileStore(tmp);
    await mac.repo.saveBook(book('b'));
    final f = File(p.join(store.libraryDir.path, 'b', '0.mp3'));
    await f.parent.create(recursive: true);
    await f.writeAsBytes([1, 2, 3]);
    await mac.repo.saveBookFiles('b', [
      const BookFile(id: 'b-0', bookId: 'b', ordinal: 0, fileName: '0.mp3', sizeBytes: 3, duration: Duration(hours: 21), localPath: 'b/0.mp3'),
    ]);
    await mac.sync();
    await phone.sync();

    player = FakePlayer();
    controller = PlaybackController(handler: player, repo: mac.repo, store: store, settings: await Settings.load(), now: () => time);
    offers = mac.engine.arrived.listen((c) => controller.placeArrived(c));
    await controller.open((await mac.repo.getBook('b'))!, play: false);
    player.position = min(10);
    await controller.saveNow();
  });

  tearDown(() async {
    await offers.cancel();
    await controller.dispose();
    await phone.close();
    await mac.close();
    await tmp.delete(recursive: true);
  });

  Future<void> listenOnPhone(Duration at) async {
    time = time.add(const Duration(minutes: 5));
    await phone.repo.saveProgress(Progress(bookId: 'b', position: at, listenedAt: time));
    await phone.sync();
    await mac.sync();
    await pumpEventQueue();
  }

  test('a newer place from another device is offered, with its name', () async {
    await listenOnPhone(const Duration(hours: 4, minutes: 12, seconds: 30));
    expect(controller.newerPlace.value, const Duration(hours: 4, minutes: 12, seconds: 30));
    expect(controller.newerPlaceFrom, 'iPhone');
    expect(player.position, min(10), reason: 'playback never moves by itself');

    await controller.jumpToNewerPlace();
    expect(player.position, const Duration(hours: 4, minutes: 12, seconds: 30));
    expect(controller.newerPlace.value, isNull);
  });

  test('offered while playing too, without stopping', () async {
    await player.play();
    await listenOnPhone(min(90));
    expect(controller.newerPlace.value, min(90));
    expect(player.playing, isTrue);
  });

  test('a place close to where the player is isn\'t offered', () async {
    await listenOnPhone(min(10) + const Duration(seconds: 20));
    expect(controller.newerPlace.value, isNull);
  });

  test('another book\'s place isn\'t offered', () async {
    await phone.repo.saveBook(book('other'));
    time = time.add(min(5));
    await phone.repo.saveProgress(Progress(bookId: 'other', position: min(50), listenedAt: time));
    await phone.sync();
    await mac.sync();
    await pumpEventQueue();
    expect(controller.newerPlace.value, isNull);
  });

  test('Stay keeps this place and sends it, so the phone follows', () async {
    await listenOnPhone(min(90));
    time = time.add(const Duration(seconds: 10));
    await controller.stayHere();
    expect(controller.newerPlace.value, isNull);
    expect(player.position, min(10));
    await mac.sync();
    await phone.sync();
    expect((await phone.repo.getProgress('b'))!.position, min(10));
  });
}
