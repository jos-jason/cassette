import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/ui/collections/add_to_collection.dart';
import 'package:cassette/ui/collections/collections_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Book book(String id, {String series = '', String author = '', String number = ''}) =>
    Book(id: id, title: 'Book $id', series: series, author: author, bookNumber: number, dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026));

void main() {
  group('repository', () {
    late CassetteDatabase db;
    late LibraryRepository repo;
    setUp(() async {
      db = CassetteDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db, SyncClock('t'));
      for (final id in ['a', 'b', 'c']) {
        await repo.saveBook(book(id));
      }
      await repo.saveGroup('g', 'Favourites');
    });
    tearDown(() => db.close());

    test('books keep the order they were added in, and are added once', () async {
      await repo.appendToGroup('g', 'c');
      await repo.appendToGroup('g', 'a');
      await repo.appendToGroup('g', 'c');
      await repo.appendToGroup('g', 'b');
      expect((await repo.watchGroups().first).single.bookIds, ['c', 'a', 'b']);
    });

    test('removing a book from a collection keeps it in the library', () async {
      await repo.appendToGroup('g', 'a');
      await repo.removeFromGroup('g', 'a');
      expect((await repo.watchGroups().first).single.bookIds, isEmpty);
      expect(await repo.getBook('a'), isNotNull);
    });

    test('deleting a collection keeps its books', () async {
      await repo.appendToGroup('g', 'a');
      await repo.deleteGroup('g');
      expect(await repo.watchGroups().first, isEmpty);
      expect(await repo.getBook('a'), isNotNull);
    });

    test('a book removed from the library leaves its collections', () async {
      await repo.appendToGroup('g', 'a');
      await repo.appendToGroup('g', 'b');
      await repo.deleteBook('a');
      expect((await repo.watchGroups().first).single.bookIds, ['b']);
    });
  });

  for (final simple in [false, true]) {
    testWidgets('collections screen (${simple ? 'simple list' : 'cassettes'}): your own, series and author sections, with live counts', (tester) async {
      SharedPreferences.setMockInitialValues({'useSimpleLibrary': simple});
      final settings = await Settings.load();
      final db = CassetteDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db, SyncClock('t'));
      final tmp = Directory.systemTemp.createTempSync('collections_test');
      addTearDown(() async {
        await db.close();
        tmp.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await repo.saveBook(book('d1', series: 'Dune', author: 'Herbert', number: '1'));
        await repo.saveBook(book('d2', series: 'Dune', author: 'Herbert', number: '2'));
        await repo.saveBook(book('e', author: 'Austen'));
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWithValue(settings),
            libraryRepositoryProvider.overrideWithValue(repo),
            fileStoreProvider.overrideWithValue(FileStore(tmp)),
          ],
          child: const MaterialApp(home: CollectionsScreen()),
        ),
      );
      Future<void> settle() async {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }

      await settle();
      expect(find.text('Series'), findsOneWidget);
      expect(find.text('Authors'), findsOneWidget);
      expect(find.text('Dune'), findsOneWidget);
      expect(find.text('Herbert'), findsOneWidget, reason: 'two books by Herbert');
      expect(find.text('Austen'), findsNothing, reason: 'an author with one book gets no collection');
      expect(find.text('Your collections'), findsNothing);

      // New collection from the app bar.
      await tester.runAsync(() => repo.saveGroup('g', 'Bedtime'));
      await settle();
      expect(find.text('Your collections'), findsOneWidget);
      expect(find.text('Bedtime'), findsOneWidget);
      expect(find.text('0 books'), findsOneWidget);

      await tester.runAsync(() async {
        final g = (await repo.watchGroups().first).single;
        await repo.appendToGroup(g.id, 'e');
      });
      await settle();
      expect(find.text('1 book'), findsOneWidget);

      // Closing the database's live queries schedules zero-length timers;
      // let them run before the test ends.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    });
  }

  testWidgets('the collection name dialog trims, and cancel or blank gives nothing', (tester) async {
    final results = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(onPressed: () async => results.add(await askCollectionName(context)), child: const Text('ask')),
        ),
      ),
    );
    // The text field's blinking cursor keeps animating, so pump fixed
    // times rather than pumpAndSettle.
    Future<void> step() => tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('ask'));
    await step();
    await tester.enterText(find.byType(TextField), '  Bedtime  ');
    await tester.tap(find.text('Create'));
    await step();

    await tester.tap(find.text('ask'));
    await step();
    await tester.enterText(find.byType(TextField), '   ');
    await tester.tap(find.text('Create'));
    await step();

    await tester.tap(find.text('ask'));
    await step();
    await tester.tap(find.text('Cancel'));
    await step();

    expect(results, ['Bedtime', null, null]);
  });
}
