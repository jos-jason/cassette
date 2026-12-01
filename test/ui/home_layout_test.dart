import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/ui/common/tab_bar.dart';
import 'package:cassette/ui/home_screen.dart';
import 'package:cassette/ui/player/mini_player_bar.dart';
import 'package:cassette/ui/player/player_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<LibraryRepository> pumpHome(WidgetTester tester, Size window) async {
    tester.view
      ..physicalSize = window
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    final db = CassetteDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db, SyncClock('t'));
    final tmp = Directory.systemTemp.createTempSync('home_layout_test');
    addTearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });
    await tester.runAsync(() => repo.saveGroup('g', 'Bedtime'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWithValue(settings),
          libraryRepositoryProvider.overrideWithValue(repo),
          fileStoreProvider.overrideWithValue(FileStore(tmp)),
          // Nothing loaded: the docked player needs the real audio player.
          nowPlayingProvider.overrideWith((ref) => Stream<Book?>.value(null)),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await settle(tester);
    return repo;
  }

  Future<void> finish(WidgetTester tester) async {
    // Let the database's live queries close before the test ends.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets('a phone-sized window has the tab bar at the bottom', (tester) async {
    await pumpHome(tester, const Size(400, 800));
    expect(find.byType(CassetteTabBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(PlayerDock), findsNothing);
    await finish(tester);
  });

  testWidgets('a wide window has a rail, and pages open beside it', (tester) async {
    await pumpHome(tester, const Size(1200, 800));
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(CassetteTabBar), findsNothing);

    await tester.tap(find.text('Collections'));
    await settle(tester);
    await tester.tap(find.text('Bedtime'));
    await settle(tester);
    expect(find.text('No books in this collection yet'), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget, reason: 'the collection opens in the middle, not over the window');

    // Choosing the tab you're on goes back to its first page.
    await tester.tap(find.text('Collections'));
    await settle(tester);
    expect(find.text('No books in this collection yet'), findsNothing);
    expect(find.text('Bedtime'), findsOneWidget);

    // The other tab kept its own page.
    await tester.tap(find.text('Library'));
    await settle(tester);
    expect(find.text('Library'), findsNWidgets(2));
    await finish(tester);
  });

  testWidgets('beside the docked player, the mini bar hides and openPlayer does nothing', (tester) async {
    late BuildContext inside;
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerDock(
          child: Builder(
            builder: (context) {
              inside = context;
              // Hidden before it looks at what's playing, so no providers needed.
              return const Scaffold(body: MiniPlayerBar());
            },
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(MiniPlayerBar)), Size.zero);
    await openPlayer(inside);
    await tester.pump();
    expect(find.byType(PlayerScreen), findsNothing);
  });
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pumpAndSettle();
}
