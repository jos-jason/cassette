import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'engine/folder_backend.dart';
import 'engine/sync_engine.dart';
import 'sync_service.dart';

/// The kind of device this is, as the other devices name it until it's
/// given a name of its own.
String defaultDeviceName() {
  if (Platform.isIOS) {
    final views = PlatformDispatcher.instance.views;
    final view = views.isEmpty ? null : views.first;
    final side = view == null ? 0 : view.physicalSize.shortestSide / view.devicePixelRatio;
    return side >= 600 ? 'iPad' : 'iPhone';
  }
  if (Platform.isMacOS) return 'Mac';
  if (Platform.isAndroid) return 'Android device';
  if (Platform.isWindows) return 'Windows PC';
  if (Platform.isLinux) return 'Linux computer';
  return 'device';
}

class SyncFolderNotifier extends Notifier<String?> {
  @override
  String? build() => ref.watch(settingsProvider).syncFolder;

  /// Syncs through [folder] from now on (null: stops syncing). A new
  /// folder gets the whole library, not only what changes from now on.
  Future<void> set(String? folder) async {
    if (folder == state) return;
    if (folder != null) await ref.read(libraryRepositoryProvider).queueEverything();
    ref.read(settingsProvider).syncFolder = folder;
    ref.read(settingsProvider).lastSynced = null;
    state = folder;
  }
}

/// The folder this device syncs through; null when it doesn't sync.
final syncFolderProvider = NotifierProvider<SyncFolderNotifier, String?>(SyncFolderNotifier.new);

class DeviceNameNotifier extends Notifier<String> {
  @override
  String build() => ref.watch(settingsProvider).deviceName ?? defaultDeviceName();

  Future<void> set(String name) async {
    final trimmed = name.trim();
    ref.read(settingsProvider).deviceName = trimmed.isEmpty ? null : trimmed;
    state = trimmed.isEmpty ? defaultDeviceName() : trimmed;
    await ref.read(libraryRepositoryProvider).nameThisDevice(state);
  }
}

final deviceNameProvider = NotifierProvider<DeviceNameNotifier, String>(DeviceNameNotifier.new);

/// The other devices' names, by device ID.
final deviceNamesProvider = StreamProvider<Map<String, String>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchDeviceNames(),
);

/// Changes made here and not sent yet.
final waitingChangesProvider = StreamProvider<int>(
  (ref) => ref.watch(libraryRepositoryProvider).watchWaitingChanges(),
);

/// Sync, running, when this device syncs; null when it doesn't. Read once
/// at launch (in `main`) to start it.
final syncServiceProvider = Provider<SyncService?>((ref) {
  final folder = ref.watch(syncFolderProvider);
  if (folder == null) return null;
  final settings = ref.watch(settingsProvider);
  final repo = ref.watch(libraryRepositoryProvider);
  final engine = SyncEngine(
    db: ref.watch(databaseProvider),
    repo: repo,
    clock: ref.watch(syncClockProvider),
    backend: FolderSyncBackend(Directory(folder), settings.deviceId),
  );
  final service = SyncService(
    runSync: engine.sync,
    now: DateTime.now,
    needsNetwork: false,
    lastSynced: settings.lastSynced,
    onSynced: (at) => settings.lastSynced = at,
  );
  final controller = ref.watch(playbackControllerProvider);
  final subscriptions = <StreamSubscription<Object?>>[
    engine.arrived.listen((c) => unawaited(controller.placeArrived(c).catchError((Object e) => debugPrint('Place offer failed: $e')))),
    ref.watch(audioHandlerProvider).playingStream.listen(service.playingChanged),
  ];
  // A change made here: the count of waiting changes goes up (a sync
  // sending them takes it down).
  int? waiting;
  subscriptions.add(repo.watchWaitingChanges().listen((n) {
    if (waiting != null && n > waiting!) service.localChange();
    waiting = n;
  }));
  if (service.needsNetwork) {
    subscriptions.add(Connectivity().onConnectivityChanged.listen((r) => service.onlineChanged(!r.every((c) => c == ConnectivityResult.none))));
  }
  final lifecycle = AppLifecycleListener(
    onShow: () => service.foregroundChanged(true),
    onResume: () => service.foregroundChanged(true),
    onHide: () => service.foregroundChanged(false),
  );
  unawaited(() async {
    try {
      await repo.nameThisDevice(ref.read(deviceNameProvider));
    } catch (e) {
      debugPrint('Could not name this device: $e');
    }
    service.start();
  }());
  ref.onDispose(() {
    lifecycle.dispose();
    for (final s in subscriptions) {
      unawaited(s.cancel());
    }
    unawaited(service.dispose().whenComplete(engine.dispose));
  });
  return service;
});
