import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' show ClientException;

import 'engine/folder_backend.dart';
import 'pocketbase/pb_client.dart' show PbException;
import 'pocketbase/pocketbase_backend.dart' show ServerProblem;

enum SyncPhase {
  /// Waiting for the next sync; the last one worked (or none has run).
  idle,
  syncing,

  /// No network, for a backend that needs one. Syncs when it's back.
  offline,

  /// The last sync failed; [SyncStatus.retryAt] says when it tries again.
  failing,
}

@immutable
class SyncStatus {
  const SyncStatus({this.phase = SyncPhase.idle, this.lastSynced, this.error, this.retryAt});

  final SyncPhase phase;
  final DateTime? lastSynced;

  /// What went wrong last time, in plain words.
  final String? error;
  final DateTime? retryAt;

  SyncStatus copyWith({SyncPhase? phase, DateTime? lastSynced, String? Function()? error, DateTime? Function()? retryAt}) => SyncStatus(
    phase: phase ?? this.phase,
    lastSynced: lastSynced ?? this.lastSynced,
    error: error == null ? this.error : error(),
    retryAt: retryAt == null ? this.retryAt : retryAt(),
  );

  @override
  bool operator ==(Object other) =>
      other is SyncStatus && other.phase == phase && other.lastSynced == lastSynced && other.error == error && other.retryAt == retryAt;

  @override
  int get hashCode => Object.hash(phase, lastSynced, error, retryAt);

  @override
  String toString() => 'SyncStatus($phase, last $lastSynced, error $error, retry $retryAt)';
}

/// Decides when the sync engine runs (plan §3):
/// - when it starts (the app opening) and when the app comes back;
/// - shortly after a change made here ([localChangeDelay]), so edits
///   reach the other devices without a sync per keystroke;
/// - just after a pause ([pauseDelay], once the player has saved the
///   place), so another device can pick it up;
/// - every [playingInterval] while playing, otherwise every [idleInterval];
/// - shortly after [remote] says another device sent something
///   ([remoteDelay], so a burst makes one sync), listening only while
///   the app is on screen and online;
/// - once more as the app leaves the screen, and not again until it's
///   back (phones stop background work anyway).
///
/// Offline (for a backend that needs the network) it waits for the
/// network. After a failure it waits longer each time, from
/// [firstRetry] up to [maxRetry]; a sync that works goes back to normal.
/// "Sync now" always runs.
class SyncService {
  SyncService({
    required this.runSync,
    required this.now,
    this.needsNetwork = true,
    DateTime? lastSynced,
    this.onSynced,
    this.remote,
    this.remoteDelay = const Duration(seconds: 1),
    this.localChangeDelay = const Duration(seconds: 10),
    this.pauseDelay = const Duration(seconds: 2),
    this.playingInterval = const Duration(minutes: 2),
    this.idleInterval = const Duration(minutes: 10),
    this.firstRetry = const Duration(seconds: 30),
    this.maxRetry = const Duration(minutes: 15),
  }) : status = ValueNotifier(SyncStatus(lastSynced: lastSynced));

  /// One sync (the engine's `sync`).
  final Future<Object?> Function() runSync;
  final DateTime Function() now;

  /// Whether syncing needs the network (a server does; a folder on this
  /// device doesn't, whatever keeps it in step with the others).
  final bool needsNetwork;

  /// Called after each sync that worked, to keep its time.
  final void Function(DateTime at)? onSynced;

  final Duration localChangeDelay;

  /// Says when another device sent something (a server that can).
  final Stream<void> Function()? remote;
  final Duration remoteDelay;
  StreamSubscription<void>? _listening;
  Timer? _remoteSoon;
  final Duration pauseDelay;
  final Duration playingInterval;
  final Duration idleInterval;
  final Duration firstRetry;
  final Duration maxRetry;

  final ValueNotifier<SyncStatus> status;

  var _started = false;
  var _disposed = false;
  var _foreground = true;
  var _online = true;
  var _playing = false;
  var _failures = 0;
  Timer? _next;
  Timer? _soon;
  Timer? _afterPause;
  Future<void>? _running;
  var _again = false;

  /// Starts with a sync.
  void start() {
    if (_started) return;
    _started = true;
    _listen();
    unawaited(syncNow());
  }

  /// Listens to [remote] while that makes sense, and not otherwise.
  void _listen() {
    final wanted = _started && !_disposed && _foreground && (_online || !needsNetwork);
    if (!wanted) {
      _remoteSoon?.cancel();
      unawaited(_listening?.cancel());
      _listening = null;
    } else if (remote case final open? when _listening == null) {
      _listening = open().listen((_) => _remoteChange());
    }
  }

  void _remoteChange() {
    // While failing, the retry timer decides.
    if (!_started || _disposed || !_foreground || _failures > 0) return;
    // The first event of a burst starts the clock; later ones don't push
    // it back, so a steady stream still gets through.
    if (_remoteSoon?.isActive ?? false) return;
    _remoteSoon = Timer(remoteDelay, () => unawaited(syncNow()));
  }

  /// A change was made on this device.
  void localChange() {
    if (!_started || _disposed || !_foreground || _failures > 0) return;
    _soon?.cancel();
    _soon = Timer(localChangeDelay, () => unawaited(syncNow()));
  }

  void playingChanged(bool playing) {
    if (playing == _playing) return;
    _playing = playing;
    if (!_started || _disposed || !_foreground) return;
    if (!playing && _failures == 0) {
      // Paused: send the place, for whichever device comes next. Its
      // own timer, so the save that pausing makes doesn't push it back.
      _afterPause?.cancel();
      _afterPause = Timer(pauseDelay, () => unawaited(syncNow()));
    } else if (_failures == 0) {
      _schedule(playingInterval);
    }
  }

  /// The app came to the front ([foreground]) or left it.
  void foregroundChanged(bool foreground) {
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (!_started || _disposed) return;
    _listen();
    if (foreground) {
      unawaited(syncNow());
    } else {
      // One last send of what's waiting, then nothing until it's back.
      _soon?.cancel();
      _afterPause?.cancel();
      _next?.cancel();
      unawaited(_sync(leaving: true));
    }
  }

  void onlineChanged(bool online) {
    if (online == _online) return;
    _online = online;
    if (!_started || _disposed || !needsNetwork) return;
    _listen();
    if (online) {
      _failures = 0;
      unawaited(syncNow());
    } else {
      _soon?.cancel();
      _afterPause?.cancel();
      _next?.cancel();
      status.value = status.value.copyWith(phase: SyncPhase.offline, retryAt: () => null);
    }
  }

  /// Syncs now ("Sync now", or a trigger above). Completes when it's
  /// done, worked or not (see [status]). A call during a sync runs one
  /// more after it, so nothing made meanwhile waits for the next timer.
  Future<void> syncNow() => _sync();

  Future<void> _sync({bool leaving = false}) async {
    if (_disposed || (!_foreground && !leaving)) return;
    if (needsNetwork && !_online) {
      status.value = status.value.copyWith(phase: SyncPhase.offline, retryAt: () => null);
      return;
    }
    if (_running case final running?) {
      _again = true;
      return running;
    }
    _soon?.cancel();
    _afterPause?.cancel();
    final run = _run(leaving: leaving);
    _running = run;
    try {
      await run;
    } finally {
      _running = null;
    }
    if (_again && !_disposed) {
      _again = false;
      await _sync(leaving: leaving);
    }
  }

  Future<void> _run({required bool leaving}) async {
    _next?.cancel();
    status.value = status.value.copyWith(phase: SyncPhase.syncing);
    try {
      await runSync();
      if (_disposed) return;
      _failures = 0;
      final at = now();
      onSynced?.call(at);
      status.value = SyncStatus(lastSynced: at);
      if (!leaving && _foreground) _schedule(_playing ? playingInterval : idleInterval);
    } catch (e) {
      if (_disposed) return;
      _failures++;
      final wait = _retryAfter(_failures);
      status.value = status.value.copyWith(
        phase: SyncPhase.failing,
        error: () => describeSyncError(e),
        retryAt: () => leaving || !_foreground ? null : now().add(wait),
      );
      if (!leaving && _foreground) _schedule(wait);
    }
  }

  Duration _retryAfter(int failures) {
    var wait = firstRetry;
    for (var i = 1; i < failures && wait < maxRetry; i++) {
      wait *= 2;
    }
    return wait > maxRetry ? maxRetry : wait;
  }

  void _schedule(Duration after) {
    _next?.cancel();
    if (_disposed || !_foreground) return;
    _next = Timer(after, () => unawaited(syncNow()));
  }

  /// Waits for a sync that's running, so the engine isn't closed under it.
  Future<void> dispose() async {
    _disposed = true;
    _soon?.cancel();
    _afterPause?.cancel();
    _next?.cancel();
    _listen(); // Disposed, so this closes it.
    try {
      await _running;
    } catch (_) {}
    status.dispose();
  }
}

/// A sync error in plain words.
String describeSyncError(Object e) => switch (e) {
  SyncFolderMissing(:final path) => "Can't find the sync folder at $path. Is it still there? If not, choose it again on the Sync screen.",
  PathAccessException() => "Cassette isn't allowed to use the sync folder.",
  FileSystemException(:final message, :final osError) => "Couldn't use the sync folder: ${osError?.message ?? message}.",
  ServerProblem(:final message) => message,
  PbException(:final status) when status == 401 || status == 403 => 'The sync server didn\'t accept your sign-in. Sign in again.',
  PbException(:final status) when status >= 500 => 'The sync server had a problem. It will try again.',
  SocketException() || HttpException() || ClientException() => "Can't reach the sync server. Is it running, and is your VPN (such as Tailscale) switched on?",
  TimeoutException() => 'The sync server took too long to answer. If it is at home, is your VPN (such as Tailscale) switched on?',
  _ => 'Sync stopped with an error: $e',
};
