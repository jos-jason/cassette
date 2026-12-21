import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:path_provider/path_provider.dart';

import 'data/file_store.dart';
import 'data/settings.dart';
import 'diagnostics/app_log.dart';
import 'library/legacy/legacy_library.dart';
import 'library/legacy/legacy_migration.dart';
import 'platform/mac_menu.dart';
import 'platform/native_files.dart';
import 'platform/siri.dart';
import 'playback/audio_handler.dart';
import 'playback/spike/playback_spike_screen.dart';
import 'ui/cassette/spike/cassette_spike_screen.dart';
import 'platform/app_icon.dart';
import 'providers.dart';
import 'sync/sync_providers.dart';
import 'ui/home_screen.dart';
import 'ui/legacy_gate.dart';
import 'ui/playback_shortcuts.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  // Installed over the Swift app? Its settings come across before anything
  // reads them; its library is brought in by LegacyGate.
  LegacySnapshot? legacy;
  try {
    legacy = LegacySnapshot.fromChannel(await const NativeFiles().legacyLibrary());
    if (legacy != null) LegacyMigration.copySettings(settings, legacy);
  } catch (e) {
    debugPrint('Could not read the old library: $e');
  }
  final support = await getApplicationSupportDirectory();
  await AppLog.install(support);
  final store = FileStore(support);
  await store.libraryDir.create(recursive: true);
  // Copied audiobooks can be gigabytes: keep them out of iCloud backups.
  unawaited(
    const NativeFiles().excludeFromBackup(store.libraryDir).catchError((Object e) {
      debugPrint('Could not exclude the library from backup: $e');
    }),
  );
  final audio = await CassetteAudioHandler.init(skipInterval: Duration(seconds: settings.skipSeconds));
  final container = ProviderContainer(
    overrides: [settingsProvider.overrideWithValue(settings), fileStoreProvider.overrideWithValue(store), audioHandlerProvider.overrideWithValue(audio),
      legacySnapshotProvider.overrideWithValue(legacy),
    ],
  );
  // Tidy up pictures no book uses (removed books, replaced covers).
  unawaited(
    () async {
      final used = await container.read(libraryRepositoryProvider).usedArtPaths();
      final n = await store.deleteUnusedArt(used);
      if (n > 0) debugPrint('Deleted $n unused pictures');
    }().catchError((Object e) => debugPrint('Art clean-up failed: $e')),
  );
  // The last book comes back paused, so the mini player is there at launch.
  unawaited(
    () async {
      final controller = container.read(playbackControllerProvider);
      try {
        await controller.restoreLast();
      } catch (e) {
        debugPrint('Could not reopen the last book: $e');
      }
      // After it, so that Siri's "resume" finds the last book loaded.
      if (Platform.isIOS || Platform.isMacOS) {
        await SiriBridge(controller: controller, repo: container.read(libraryRepositoryProvider)).start();
      }
    }().catchError((Object e) => debugPrint('Could not set up Siri: $e')),
  );
  // Sync, if this device syncs: starts with a sync. A folder from Files
  // has to be handed back by the system first.
  try {
    await container.read(syncFolderProvider.notifier).restoreAccess();
    container.read(syncServiceProvider);
  } catch (e) {
    debugPrint('Could not start sync: $e');
  }
  // The Mac's Dock icon lasts only while running, so put it back.
  if (Platform.isMacOS && settings.appIcon != AppIconChoice.original.name) {
    unawaited(applyAppIcon(AppIconChoice.values.asNameMap()[settings.appIcon] ?? AppIconChoice.original)
        .catchError((Object e) => debugPrint('Could not set the icon: $e')));
  }
  runApp(UncontrolledProviderScope(container: container, child: const CassetteApp()));
}

class CassetteApp extends ConsumerWidget {
  const CassetteApp({super.key});

  /// For the Mac menu bar, which sits above the navigator.
  static final _navigator = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    return MaterialApp(
      title: 'Cassette',
      navigatorKey: _navigator,
      debugShowCheckedModeBanner: false,
      theme: CassetteTheme.light(),
      darkTheme: CassetteTheme.dark(),
      themeMode: switch (appearance) {
        AppAppearance.system => ThemeMode.system,
        AppAppearance.light => ThemeMode.light,
        AppAppearance.dark => ThemeMode.dark,
      },
      builder: (context, child) {
        final controller = ref.watch(playbackControllerProvider);
        final app = PlaybackShortcuts(
          isActive: () => controller.currentBook != null,
          togglePlay: controller.togglePlay,
          skipBackward: controller.skipBackward,
          skipForward: controller.skipForward,
          previousChapter: controller.previousChapter,
          nextChapter: controller.nextChapter,
          child: child!,
        );
        return Platform.isMacOS ? MacMenuBar(navigatorKey: _navigator, child: app) : app;
      },
      home: const bool.fromEnvironment('CASSETTE_SPIKE_AUTORUN')
          ? const CassetteSpikeScreen()
          : const bool.fromEnvironment('SPIKE_AUTORUN')
          ? PlaybackSpikeScreen(handler: ref.read(audioHandlerProvider))
          : const LegacyGate(child: HomeScreen()),
    );
  }
}
