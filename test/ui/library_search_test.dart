import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/ui/library/export_selection.dart';
import 'package:cassette/ui/library/library_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart' show CupertinoSearchTextField;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Book book(String id, String title, String author) =>
    Book(id: id, title: title, author: author, dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026));

/// The library's search (by title or author) and "Select Books to Export",
/// as in the Swift app.
void main() {
  late CassetteDatabase db;
  late LibraryRepository repo;
  late Directory tmp;
  late Settings settings;

  Future<void> start(WidgetTester tester, Widget home, {List<Override> overrides = const []}) async {
    SharedPreferences.setMockInitialValues({'useSimpleLibrary': true});
    settings = await Settings.load();
    db = CassetteDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db, SyncClock('t'));
    tmp = Directory.systemTemp.createTempSync('library_search');
    addTearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });
    await tester.runAsync(() async {
      await repo.saveBook(book('a', 'Dune', 'Frank Herbert'));
      await repo.saveBook(book('b', 'Emma', 'Jane Austen'));
      await repo.saveBook(book('c', 'Dune Messiah', 'Frank Herbert'));
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWithValue(settings),
        libraryRepositoryProvider.overrideWithValue(repo),
        fileStoreProvider.overrideWithValue(FileStore(tmp)),
        ...overrides,
      ],
      child: MaterialApp(home: home),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets('search narrows the list by title or author, and Cancel brings everything back', (tester) async {
    await start(tester, const LibraryScreen());
    expect(find.text('Emma'), findsOneWidget);
    expect(find.byType(CupertinoSearchTextField), findsNothing);

    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(CupertinoSearchTextField), 'dune');
    await tester.pumpAndSettle();
    expect(find.text('Dune'), findsOneWidget);
    expect(find.text('Dune Messiah'), findsOneWidget);
    expect(find.text('Emma'), findsNothing);

    await tester.enterText(find.byType(CupertinoSearchTextField), 'AUSTEN');
    await tester.pumpAndSettle();
    expect(find.text('Emma'), findsOneWidget, reason: 'by author, ignoring case');
    expect(find.text('Dune'), findsNothing);

    await tester.enterText(find.byType(CupertinoSearchTextField), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoSearchTextField), findsNothing);
    expect(find.text('Emma'), findsOneWidget);
    expect(find.text('Dune'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('"Only downloaded books" hides books whose audio is not on this device, and can be turned off', (tester) async {
    await start(tester, const LibraryScreen(), overrides: [missingBooksProvider.overrideWith((ref) async => {'b'})]);
    expect(find.text('Emma'), findsOneWidget);

    await tester.tap(find.byTooltip('Sort and filter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Only downloaded books'));
    await tester.pumpAndSettle();
    expect(find.text('Emma'), findsNothing, reason: 'its audio is missing here');
    expect(find.text('Dune'), findsOneWidget);
    expect(settings.onlyDownloaded, isTrue, reason: 'remembered');

    await tester.tap(find.byTooltip('Sort and filter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Only downloaded books'));
    await tester.pumpAndSettle();
    expect(find.text('Emma'), findsOneWidget);
    expect(settings.onlyDownloaded, isFalse);
    await finish(tester);
  });

  testWidgets('selecting books to export: the count follows, and Select All ticks or clears them all', (tester) async {
    final books = [book('a', 'Dune', 'Frank Herbert'), book('b', 'Emma', 'Jane Austen')];
    await start(tester, ExportSelectionScreen(books: books));
    expect(find.text('Select Books to Export'), findsOneWidget);
    expect(find.text('Export (0)'), findsOneWidget);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Export (0)')).onPressed, isNull);

    await tester.tap(find.text('Dune'));
    await tester.pump();
    expect(find.text('Export (1)'), findsOneWidget);

    await tester.tap(find.text('Select All'));
    await tester.pump();
    expect(find.text('Export (2)'), findsOneWidget);
    await tester.tap(find.text('Select All'));
    await tester.pump();
    expect(find.text('Export (0)'), findsOneWidget);
    await finish(tester);
  });
}
