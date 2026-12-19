import 'dart:async';

import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/sync_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// When sync runs (plan §3), on a fake clock.
void main() {
  late List<Duration> runs;
  late Object? failWith;
  late Completer<void>? hold;

  SyncService service(FakeAsync time, {bool needsNetwork = true, Stream<void> Function()? remote}) {
    final start = time.elapsed;
    return SyncService(
      now: () => DateTime.utc(2026, 11, 20).add(time.elapsed),
      needsNetwork: needsNetwork,
      remote: remote,
      runSync: () async {
        runs.add(time.elapsed - start);
        if (hold case final h?) await h.future;
        if (failWith case final e?) throw e;
        return null;
      },
    );
  }

  setUp(() {
    runs = [];
    failWith = null;
    hold = null;
  });

  Duration min(int n) => Duration(minutes: n);
  Duration sec(int n) => Duration(seconds: n);

  test('syncs on start, then every 10 minutes, every 2 while playing', () {
    fakeAsync((time) {
      final s = service(time)..start();
      time.flushMicrotasks();
      expect(runs, [Duration.zero]);
      expect(s.status.value.phase, SyncPhase.idle);
      expect(s.status.value.lastSynced, DateTime.utc(2026, 11, 20));

      time.elapse(min(10));
      expect(runs, [Duration.zero, min(10)]);

      s.playingChanged(true);
      time.elapse(min(5));
      expect(runs, [Duration.zero, min(10), min(12), min(14)]);
    });
  });

  test('another device sending something syncs a second later, once for a burst', () {
    fakeAsync((time) {
      final remote = StreamController<void>.broadcast();
      final s = service(time, remote: () => remote.stream)..start();
      time.flushMicrotasks();
      runs.clear();
      for (var i = 0; i < 5; i++) {
        remote.add(null);
        time.elapse(const Duration(milliseconds: 100));
      }
      time.elapse(sec(1));
      expect(runs, [sec(1)]);
      s.dispose();
      time.flushMicrotasks();
      expect(remote.hasListener, isFalse);
    });
  });

  test('it listens only while on screen and online', () {
    fakeAsync((time) {
      final remote = StreamController<void>.broadcast();
      final s = service(time, remote: () => remote.stream)..start();
      time.flushMicrotasks();
      expect(remote.hasListener, isTrue);

      s.foregroundChanged(false);
      time.flushMicrotasks();
      expect(remote.hasListener, isFalse);
      runs.clear();
      remote.add(null);
      time.elapse(min(1));
      expect(runs, isEmpty);

      s.foregroundChanged(true);
      time.flushMicrotasks();
      expect(remote.hasListener, isTrue);
      s.onlineChanged(false);
      time.flushMicrotasks();
      expect(remote.hasListener, isFalse);
      s.onlineChanged(true);
      time.flushMicrotasks();
      expect(remote.hasListener, isTrue);
      s.dispose();
      time.flushMicrotasks();
    });
  });

  test('a change made here syncs 10 seconds later, once for a burst of them', () {
    fakeAsync((time) {
      final s = service(time)..start();
      time.flushMicrotasks();
      runs.clear();
      s.localChange();
      time.elapse(sec(4));
      s.localChange();
      time.elapse(sec(4));
      s.localChange();
      time.elapse(sec(9));
      expect(runs, isEmpty, reason: 'still changing');
      time.elapse(sec(1));
      expect(runs, [sec(18)]);
    });
  });

  test('pausing syncs 2 seconds later, once the place is saved, however much is saved meanwhile', () {
    fakeAsync((time) {
      final s = service(time)..start();
      s.playingChanged(true);
      time.elapse(sec(30));
      runs.clear();
      s.playingChanged(false);
      time.elapse(sec(1));
      s.localChange(); // the player saving the place
      expect(runs, isEmpty);
      time.elapse(sec(1));
      expect(runs, [sec(32)]);
    });
  });

  test('after a failure it waits longer each time, up to 15 minutes, and recovers', () {
    fakeAsync((time) {
      failWith = const SyncFolderMissing('/Volumes/Gone');
      final s = service(time)..start();
      time.flushMicrotasks();
      expect(s.status.value.phase, SyncPhase.failing);
      expect(s.status.value.error, "Can't find the sync folder at /Volumes/Gone. Is it still there? If not, choose it again on the Sync screen.");
      expect(s.status.value.retryAt, DateTime.utc(2026, 11, 20).add(sec(30)));

      // Changes made meanwhile don't hurry it.
      s.localChange();
      time.elapse(sec(29));
      expect(runs, [Duration.zero]);

      time.elapse(const Duration(hours: 1));
      final gaps = [for (var i = 1; i < runs.length; i++) runs[i] - runs[i - 1]];
      expect(gaps.take(6), [sec(30), min(1), min(2), min(4), min(8), min(15)]);
      expect(gaps.skip(5), everyElement(min(15)));

      failWith = null;
      runs.clear();
      unawaited(s.syncNow());
      time.flushMicrotasks();
      expect(s.status.value.phase, SyncPhase.idle);
      expect(s.status.value.error, isNull);
      runs.clear();
      time.elapse(min(10));
      expect(runs, hasLength(1), reason: 'back to every 10 minutes');
    });
  });

  test('leaving the screen sends once, then nothing until the app is back', () {
    fakeAsync((time) {
      final s = service(time)..start();
      time.flushMicrotasks();
      s.localChange();
      time.elapse(sec(3));
      runs.clear();
      s.foregroundChanged(false);
      time.flushMicrotasks();
      expect(runs, [sec(3)]);
      time.elapse(const Duration(hours: 2));
      s.localChange();
      unawaited(s.syncNow());
      time.elapse(min(1));
      expect(runs, [sec(3)], reason: 'nothing in the background');

      s.foregroundChanged(true);
      time.flushMicrotasks();
      expect(runs, hasLength(2));
    });
  });

  test('offline it waits for the network, which a folder doesn\'t need', () {
    fakeAsync((time) {
      final s = service(time)..start();
      time.flushMicrotasks();
      runs.clear();
      s.onlineChanged(false);
      expect(s.status.value.phase, SyncPhase.offline);
      time.elapse(const Duration(hours: 1));
      unawaited(s.syncNow());
      time.flushMicrotasks();
      expect(runs, isEmpty);
      s.onlineChanged(true);
      time.flushMicrotasks();
      expect(runs, hasLength(1));
      expect(s.status.value.phase, SyncPhase.idle);

      final folder = service(time, needsNetwork: false)..start();
      folder.onlineChanged(false);
      time.flushMicrotasks();
      expect(folder.status.value.phase, SyncPhase.idle);
    });
  });

  test('asking during a sync runs one more after it', () {
    fakeAsync((time) {
      hold = Completer();
      final s = service(time)..start();
      time.flushMicrotasks();
      expect(s.status.value.phase, SyncPhase.syncing);
      unawaited(s.syncNow());
      unawaited(s.syncNow());
      time.flushMicrotasks();
      expect(runs, hasLength(1));
      hold!.complete();
      hold = null;
      time.flushMicrotasks();
      expect(runs, hasLength(2), reason: 'one more, not one per ask');
    });
  });

  test('plain words for what went wrong', () {
    expect(describeSyncError(const SyncFolderMissing('/x')), contains("Can't find the sync folder at /x"));
    expect(describeSyncError(TimeoutException('t')), 'The sync server took too long to answer. If it is at home, is your VPN (such as Tailscale) switched on?');
  });
}
