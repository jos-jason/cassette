import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/native_files.dart';
import '../providers.dart';
import 'engine/backend.dart';
import 'engine/folder_backend.dart';
import 'engine/saf_folder_store.dart';
import 'engine/sync_engine.dart';
import 'file_sync.dart';
import 'pocketbase/pb_account.dart';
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
  /// A device syncs through one place: this signs out of a server.
  ///
  /// Where the system wants a bookmark to give the folder back after a
  /// restart (iOS, macOS), pass it as [bookmark]; [name] is what to show.
  Future<void> set(String? folder, {String? bookmark, String? name}) async {
    final settings = ref.read(settingsProvider);
    if (folder == state && bookmark == null) return;
    if (folder != null) {
      await ref.read(libraryRepositoryProvider).queueEverything();
      await ref.read(pbAccountProvider.notifier).signOut();
    }
    // Letting go of the old folder. (On iOS choosing another one already
    // did, and the new one must stay open.)
    if (state != null && folder != state) {
      final native = ref.read(nativeFilesProvider);
      if (folder == null) {
        await native.closeSyncFolder(state);
      } else if (NativeFiles.isContentFolder(state!)) {
        await native.closeSyncFolder(state);
      }
    }
    settings.syncFolder = folder;
    settings.syncFolderBookmark = folder == null ? null : bookmark;
    settings.syncFolderName = folder == null ? null : name;
    settings.lastSynced = null;
    state = folder;
  }

  /// At launch: gets the folder back from its bookmark, so reading and
  /// writing it works again. A folder that can't be had again stays set
  /// (sync then says so and the folder can be chosen again), not
  /// quietly dropped.
  Future<void> restoreAccess() async {
    final settings = ref.read(settingsProvider);
    final bookmark = settings.syncFolderBookmark;
    if (state == null || bookmark == null || NativeFiles.isContentFolder(state!)) return; // Android keeps its permission itself.
    try {
      final r = await ref.read(nativeFilesProvider).openSyncFolder(bookmark);
      if (r.refreshed != null) settings.syncFolderBookmark = r.refreshed;
      if (r.path != state) {
        settings.syncFolder = r.path;
        state = r.path;
      }
    } on SyncFolderAccessLost catch (e) {
      debugPrint('The sync folder is no longer available: $e');
    } catch (e) {
      debugPrint('Could not open the sync folder: $e');
    }
  }
}

/// Platform file calls; replaced in tests.
final nativeFilesProvider = Provider<NativeFiles>((ref) => const NativeFiles());

/// The folder this device syncs through; null when it doesn't sync.
final syncFolderProvider = NotifierProvider<SyncFolderNotifier, String?>(SyncFolderNotifier.new);

/// Where the server sign-in is kept (the keychain; memory in tests).
final pbTokenStoreProvider = Provider<PbTokenStore>((ref) => SecurePbTokenStore());

class PbAccountNotifier extends Notifier<PbAccount?> {
  @override
  PbAccount? build() => PbAccount.fromJson(ref.watch(settingsProvider).serverAccount);

  /// Syncs with [account] from now on. A new server (or account) gets the
  /// whole library; signing in again to the same one doesn't.
  Future<void> signedIn(PbAccount account, String token) async {
    final before = state;
    await ref.read(pbTokenStoreProvider).write(account, token);
    if (before == null || !before.isSame(account)) {
      if (before != null) await ref.read(pbTokenStoreProvider).delete(before);
      await ref.read(libraryRepositoryProvider).queueEverything();
      ref.read(settingsProvider).lastSynced = null;
      await ref.read(syncFolderProvider.notifier).set(null);
    }
    ref.read(settingsProvider).serverAccount = account.toJson();
    // A new object, so the session starts over with the new sign-in even
    // when it's the same account again.
    state = PbAccount(url: account.url, email: account.email, userId: account.userId);
  }

  /// Stops syncing with the server. The library stays on this device and
  /// on the server.
  Future<void> signOut() async {
    final account = state;
    if (account == null) return;
    await ref.read(pbTokenStoreProvider).delete(account);
    ref.read(settingsProvider).serverAccount = null;
    ref.read(settingsProvider).lastSynced = null;
    state = null;
  }
}

/// The server this device syncs with; null when it doesn't.
final pbAccountProvider = NotifierProvider<PbAccountNotifier, PbAccount?>(PbAccountNotifier.new);

final pbSessionProvider = Provider<PbSession?>((ref) {
  final account = ref.watch(pbAccountProvider);
  if (account == null) return null;
  final session = PbSession(account, ref.watch(pbTokenStoreProvider));
  ref.onDispose(session.close);
  return session;
});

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

/// Where this device syncs; null when it doesn't.
final syncBackendProvider = Provider<SyncBackend?>((ref) {
  if (ref.watch(pbSessionProvider) case final session?) return session.backend;
  final folder = ref.watch(syncFolderProvider);
  if (folder == null) return null;
  final native = ref.watch(nativeFilesProvider);
  if (NativeFiles.isContentFolder(folder)) {
    return FolderSyncBackend.over(SafFolderStore(folder, name: ref.watch(settingsProvider).syncFolderName), ref.watch(settingsProvider).deviceId);
  }
  return FolderSyncBackend(
    Directory(folder),
    ref.watch(settingsProvider).deviceId,
    materialize: native.picksSyncFolder ? native.ensureLocal : null,
  );
});

/// Sends audio and pictures, and fetches the books of other devices.
final fileSyncProvider = Provider<FileSync?>((ref) {
  final backend = ref.watch(syncBackendProvider);
  if (backend == null) return null;
  final settings = ref.read(settingsProvider);
  final session = ref.watch(pbSessionProvider);
  final files = FileSync(
    prepare: session?.prepare,
    repo: ref.watch(libraryRepositoryProvider),
    store: ref.watch(fileStoreProvider),
    backend: backend,
    wifiOnly: () => settings.downloadOnWifiOnly,
    excluded: () => settings.noUploadBooks,
    paused: () => settings.uploadsPaused,
  );
  ref.onDispose(files.dispose);
  return files;
});

/// What's in the sync folder, in bytes (read when the Sync screen opens).
final syncFolderSpaceProvider = FutureProvider.autoDispose<int?>((ref) async {
  final files = ref.watch(fileSyncProvider);
  if (files == null) return null;
  try {
    return await files.spaceUsed();
  } catch (_) {
    return null;
  }
});

/// Sync, running, when this device syncs; null when it doesn't. Read once
/// at launch (in `main`) to start it.
final syncServiceProvider = Provider<SyncService?>((ref) {
  final backend = ref.watch(syncBackendProvider);
  final files = ref.watch(fileSyncProvider);
  if (backend == null || files == null) return null;
  final settings = ref.watch(settingsProvider);
  final repo = ref.watch(libraryRepositoryProvider);
  final session = ref.watch(pbSessionProvider);
  final engine = SyncEngine(
    db: ref.watch(databaseProvider),
    repo: repo,
    clock: ref.watch(syncClockProvider),
    backend: backend,
  );
  final service = SyncService(
    runSync: () async {
      await session?.prepare();
      // Away for longer than deletions are kept: something deleted
      // elsewhere may come back (shown once on the Sync screen).
      final last = settings.lastSynced;
      if (last != null && DateTime.now().difference(last) > const Duration(days: 90)) {
        settings.awayTooLong = true;
        // Others have cleared old deletions. Take in what happened
        // meanwhile first, then send what's left again, so a record
        // edited here comes back whole, not in part.
        await engine.sync();
        await repo.queueEverything();
      }
      final report = await engine.sync();
      // Files go on after the sync, which doesn't wait for them.
      unawaited(files.run().catchError((Object e) => debugPrint('Sending files failed: $e')));
      return report;
    },
    now: DateTime.now,
    needsNetwork: session != null,
    lastSynced: settings.lastSynced,
    remote: backend is LiveChanges ? () => (backend as LiveChanges).remoteChanged(settings.deviceId) : null,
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
