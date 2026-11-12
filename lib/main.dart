import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/settings.dart';
import 'providers.dart';
import 'ui/library/library_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  runApp(ProviderScope(
    overrides: [settingsProvider.overrideWithValue(settings)],
    child: const CassetteApp(),
  ));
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
      home: const LibraryScreen(),
    );
  }
}
