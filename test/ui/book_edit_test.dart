import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/ui/library/book_edit_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Book book(String id, {String series = '', String? text}) => Book(
      id: id,
      title: 'Book $id',
      series: series,
      customTextColorHex: text,
      dateAdded: DateTime.utc(2026),
      lastInteracted: DateTime.utc(2026),
    );

void main() {
  test('hex colors round-trip in the Swift app\'s format', () {
    expect(parseHexColor('#C8553D'), 0xFFC8553D);
    expect(parseHexColor('c8553d'), 0xFFC8553D);
    expect(parseHexColor('#C8553'), isNull);
    expect(parseHexColor('#GGGGGG'), isNull);
    expect(parseHexColor(null), isNull);
    expect(hexColor(0x80C8553D), '#C8553D', reason: 'alpha is dropped');
    expect(hexColor(0xFF00000A), '#00000A');
  });

  group('repository', () {
    late CassetteDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = CassetteDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db, SyncClock('t'));
    });
    tearDown(() => db.close());

    test('deleteArt removes one kind of picture only', () async {
      await repo.saveBook(book('a'));
      await repo.saveArt(const BookArt(bookId: 'a', kind: ArtKind.embedded, sha256: 'e', localPath: 'e.jpg'));
      await repo.saveArt(const BookArt(bookId: 'a', kind: ArtKind.cover, sha256: 'c', localPath: 'c.jpg'));
      await repo.deleteArt('a', ArtKind.cover);
      expect([for (final a in await repo.getArt('a')) a.kind], [ArtKind.embedded]);
    });

    test('applyColorsToSeries changes only that series, and only the given color', () async {
      await repo.saveBook(book('a', series: 'Dune', text: '#111111').copyWith(customColorHex: () => '#ABCDEF'));
      await repo.saveBook(book('b', series: 'Dune'));
      await repo.saveBook(book('c', series: 'Emma', text: '#222222'));
      await repo.applyColorsToSeries('Dune', textColorHex: '#FFFFFF');
      expect((await repo.getBook('a'))!.customTextColorHex, '#FFFFFF');
      expect((await repo.getBook('a'))!.customColorHex, '#ABCDEF', reason: 'box color untouched');
      expect((await repo.getBook('b'))!.customTextColorHex, '#FFFFFF');
      expect((await repo.getBook('c'))!.customTextColorHex, '#222222');
    });
  });

  testWidgets('editing and saving a book', (tester) async {
    final db = CassetteDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db, SyncClock('t'));
    final tmp = Directory.systemTemp.createTempSync('edit_test');
    addTearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });
    await tester.runAsync(() => repo.saveBook(book('a').copyWith(genre: 'Audiobooks')));
    SharedPreferences.setMockInitialValues({});
    final settings = (await tester.runAsync(Settings.load))!;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWithValue(settings),
        libraryRepositoryProvider.overrideWithValue(repo),
        fileStoreProvider.overrideWithValue(FileStore(tmp)),
        missingBooksProvider.overrideWith((ref) async => const <String>{}),
      ],
      child: MaterialApp(home: BookEditScreen(book: book('a').copyWith(genre: 'Audiobooks'))),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50))); // pictures load
    await tester.pump();

    expect(find.text('Audiobooks'), findsOneWidget, reason: 'a genre from the tags stays selectable');

    await tester.enterText(find.widgetWithText(TextField, 'Title'), '   ');
    await tester.pump();
    expect(find.text('A book needs a title'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);

    await tester.enterText(find.widgetWithText(TextField, 'Title'), '  Dune  ');
    await tester.enterText(find.widgetWithText(TextField, 'Series'), 'Dune Chronicles');
    await tester.enterText(find.widgetWithText(TextField, 'Book number'), '1');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();

    final saved = (await tester.runAsync(() => repo.getBook('a')))!;
    expect((saved.title, saved.series, saved.bookNumber, saved.genre), ('Dune', 'Dune Chronicles', '1', 'Audiobooks'));
  });
}
