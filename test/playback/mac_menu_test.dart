import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/platform/mac_menu.dart';
import 'package:cassette/playback/playback_controller.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show FakePlayer;

/// Every item in the menus, submenus and groups included, by label.
Map<String, PlatformMenuItem> items(List<PlatformMenuItem> menus) {
  final found = <String, PlatformMenuItem>{};
  void walk(PlatformMenuItem item) {
    if (item is PlatformMenuItemGroup) {
      item.members.forEach(walk);
    } else if (item is PlatformMenu) {
      item.menus.forEach(walk);
    } else if (item is! PlatformProvidedMenuItem) {
      found[item.label] = item;
    }
  }

  menus.forEach(walk);
  return found;
}

void main() {
  final called = <String>[];
  MenuActions actions() => MenuActions(
    settings: () => called.add('settings'),
    addBooks: () => called.add('addBooks'),
    addFolder: () => called.add('addFolder'),
    importExport: () => called.add('importExport'),
    togglePlay: () => called.add('togglePlay'),
    skipBackward: () => called.add('skipBackward'),
    skipForward: () => called.add('skipForward'),
    previousChapter: () => called.add('previousChapter'),
    nextChapter: () => called.add('nextChapter'),
    setSpeed: (s) => called.add('speed $s'),
    startSleepTimer: (d) => called.add('sleep ${d.inMinutes}'),
    cancelSleepTimer: () => called.add('cancelSleep'),
    addBookmark: () => called.add('bookmark'),
  );
  setUp(called.clear);

  test('with no book, playback is greyed out but the library and settings are not', () {
    final menu = items(buildMacMenu(const MenuState(), actions()));
    for (final label in ['Play', 'Skip Back', 'Skip Forward', 'Previous Chapter', 'Next Chapter', '✓ 1×', '2×', '30 Minutes', 'Cancel Timer', 'Add Bookmark…']) {
      expect(menu[label], isNotNull, reason: label);
      expect(menu[label]!.onSelected, isNull, reason: label);
    }
    for (final label in ['Settings…', 'Add Books…', 'Add Folder…', 'Import Export…']) {
      expect(menu[label]!.onSelected, isNotNull, reason: label);
    }
  });

  test('labels follow the player, and each item does its job', () {
    final menu = items(buildMacMenu(const MenuState(hasBook: true, playing: true, speed: 1.5, sleepLength: Duration(minutes: 30)), actions()));
    for (final label in ['Settings…', 'Add Books…', 'Add Folder…', 'Import Export…', 'Pause', 'Skip Back', 'Skip Forward', 'Previous Chapter',
      'Next Chapter', '✓ 1.5×', '2×', '✓ 30 Minutes', '45 Minutes', 'Cancel Timer', 'Add Bookmark…']) {
      menu[label]!.onSelected!();
    }
    expect(called, ['settings', 'addBooks', 'addFolder', 'importExport', 'togglePlay', 'skipBackward', 'skipForward', 'previousChapter',
      'nextChapter', 'speed 1.5', 'speed 2.0', 'sleep 30', 'sleep 45', 'cancelSleep', 'bookmark']);
  });

  test('no menu key is one that typing uses', () {
    final keys = [
      for (final item in items(buildMacMenu(const MenuState(hasBook: true), actions())).values)
        if (item.shortcut case final SingleActivator s) s,
    ];
    expect(keys, isNotEmpty);
    for (final k in keys) {
      expect(k.meta, isTrue, reason: '$k');
      // ⌘← and ⌘→ move the cursor to the ends of a line; with ⌥ they're free here.
      if (k.trigger.keyLabel.startsWith('Arrow')) expect(k.alt, isTrue);
    }
  });

  testWidgets('the menu bar tracks the sleep timer and speed, and opens Settings once', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    final db = CassetteDatabase(NativeDatabase.memory());
    final controller = PlaybackController(
      handler: FakePlayer(),
      repo: LibraryRepository(db, SyncClock('test')),
      store: FileStore(Directory.systemTemp),
      settings: settings,
    );
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(ProviderScope(
      overrides: [settingsProvider.overrideWithValue(settings), playbackControllerProvider.overrideWithValue(controller)],
      child: MaterialApp(
        navigatorKey: navigator,
        builder: (context, child) => MacMenuBar(navigatorKey: navigator, child: child!),
        home: const Scaffold(),
      ),
    ));
    Map<String, PlatformMenuItem> menu() => items(tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar)).menus);

    expect(menu()['Cancel Timer']!.onSelected, isNull);
    controller.startSleepTimer(const Duration(minutes: 15));
    await tester.pump();
    expect(menu()['✓ 15 Minutes'], isNotNull);
    expect(menu()['Cancel Timer'], isNotNull);
    controller.cancelSleepTimer();
    await tester.pump();
    expect(menu()['15 Minutes'], isNotNull);

    menu()['Settings…']!.onSelected!();
    menu()['Settings…']!.onSelected!();
    await tester.pumpAndSettle();
    expect(find.text('Playback Speed'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Playback Speed'), findsNothing);

    await tester.runAsync(() async {
      await controller.dispose();
      await db.close();
    });
    // The system's own items (About, Quit) exist only on a Mac.
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
