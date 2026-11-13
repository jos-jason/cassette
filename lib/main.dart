import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:path_provider/path_provider.dart';

import 'data/file_store.dart';
import 'data/settings.dart';
import 'playback/audio_handler.dart';
import 'playback/spike/playback_spike_screen.dart';
import 'ui/cassette/spike/cassette_spike_screen.dart';
import 'providers.dart';
import 'ui/library/library_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  final store = FileStore(await getApplicationSupportDirectory());
  final audio = await CassetteAudioHandler.init(
    skipInterval: Duration(seconds: settings.skipSeconds),
  );
  final container = ProviderContainer(overrides: [
    settingsProvider.overrideWithValue(settings),
    fileStoreProvider.overrideWithValue(store),
    audioHandlerProvider.overrideWithValue(audio),
  ]);
  // The last book comes back paused, so the mini player is there at launch.
  unawaited(container.read(playbackControllerProvider).restoreLast().catchError((Object e) {
    debugPrint('Could not reopen the last book: $e');
  }));
  runApp(UncontrolledProviderScope(container: container, child: const CassetteApp()));
}

class CassetteApp extends ConsumerWidget {
  const CassetteApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    return MaterialApp(
      title: 'Cassette',
      debugShowCheckedModeBanner: false,
      theme: CassetteTheme.light(),
      darkTheme: CassetteTheme.dark(),
      themeMode: switch (appearance) {
        AppAppearance.system => ThemeMode.system,
        AppAppearance.light => ThemeMode.light,
        AppAppearance.dark => ThemeMode.dark,
      },
      home: const bool.fromEnvironment('CASSETTE_SPIKE_AUTORUN')
          ? const CassetteSpikeScreen()
          : const bool.fromEnvironment('SPIKE_AUTORUN')
              ? PlaybackSpikeScreen(handler: ref.read(audioHandlerProvider))
              : const LibraryScreen(),
    );
  }
}
