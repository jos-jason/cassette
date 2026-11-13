import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/ui/cassette/cassette_shapes.dart';
import 'package:cassette/ui/cassette/cassette_view.dart';
import 'package:cassette/ui/cassette/cover_images.dart';
import 'package:cassette/ui/collections/collections_screen.dart';
import 'package:cassette/ui/library/cassette_spine.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Golden images of the hand-drawn parts: the cassette in its three
/// styles, the spines and a collection row. They catch a painter that
/// draws something different without anyone noticing.
///
/// To accept a deliberate change: `tool/test.sh --update-goldens test/ui/golden_test.dart`,
/// then look at the new images in `test/ui/goldens/` before committing.
///
/// Text is drawn in the test font (each letter a box), so the images
/// check layout, not type.
void main() {
  // Anti-aliasing differs a little between platforms, so the images are
  // compared exactly, on the platform they were made on (a Mac), and
  // skipped elsewhere (CI runs on Linux).
  final skip = !Platform.isMacOS;

  Future<void> cassettes(WidgetTester tester, Brightness brightness, String name) async {
    tester.view
      ..physicalSize = const Size(360, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final tmp = Directory.systemTemp.createTempSync('golden_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final coverFile = File('${tmp.path}/cover.png');
    // Real image work (encode, decode, blur) has to run outside the test's
    // fake clock.
    final (blurred, tint) = (await tester.runAsync(() async {
      coverFile.writeAsBytesSync(await _stripedCover());
      final blurred = await renderBlurredCover(coverFile, CassetteGeometry.shellSize);
      final c = await coverCenterColor(coverFile);
      return (blurred, c);
    }))!;
    addTearDown(blurred.dispose);
    final cover = FileImage(coverFile);

    Widget app() => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: const ValueKey('shot'),
            child: Container(
              color: brightness == Brightness.dark ? Colors.black : Colors.white,
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final style in CassetteStyle.values)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: CassetteView(isPlaying: false, style: style, cover: cover, blurredCover: blurred, tint: tint),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(app());
    // Decode the cover for the badge and the Graphic background. The
    // decoder hands over the first frame in a frame callback, so frames
    // have to keep coming while it works.
    var decoded = false;
    precacheImage(cover, tester.element(find.byKey(const ValueKey('shot')))).then((_) => decoded = true);
    for (var i = 0; i < 100 && !decoded; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(decoded, isTrue, reason: 'the cover decodes');
    await tester.pumpWidget(app());
    await tester.pump();
    await expectLater(find.byKey(const ValueKey('shot')), matchesGoldenFile('goldens/$name.png'));
  }

  testWidgets('cassette styles, dark', skip: skip, (tester) => cassettes(tester, Brightness.dark, 'cassettes_dark'));
  testWidgets('cassette styles, light', skip: skip, (tester) => cassettes(tester, Brightness.light, 'cassettes_light'));

  for (final brightness in Brightness.values) {
    testWidgets('spines and a collection row, ${brightness.name}', skip: skip, (tester) async {
      tester.view
        ..physicalSize = const Size(420, 520)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      final db = CassetteDatabase(NativeDatabase.memory());
      final store = Directory.systemTemp.createTempSync('golden_store');
      addTearDown(() async {
        await db.close();
        store.deleteSync(recursive: true);
      });
      final when = DateTime.utc(2026);
      final books = [
        Book(
          id: 'a',
          title: 'Dune',
          subtitle: 'Book One',
          author: 'Frank Herbert',
          bookNumber: '1',
          customColorHex: '#336699',
          dateAdded: when,
          lastInteracted: when,
        ),
        Book(
          id: 'b',
          title: 'A Much Longer Title That Wraps Onto Two Lines',
          author: 'Ursula Le Guin',
          customColorHex: '#E8C547',
          customTextColorHex: '#1A1A1A',
          dateAdded: when,
          lastInteracted: when,
        ),
        Book(id: 'c', title: 'No Author', customColorHex: '#7A3E48', dateAdded: when, lastInteracted: when),
      ];
      const group = BookGroup(id: 'g', name: 'Bedtime');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWithValue(settings),
            libraryRepositoryProvider.overrideWithValue(LibraryRepository(db, SyncClock('t'))),
            fileStoreProvider.overrideWithValue(FileStore(store)),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: RepaintBoundary(
                key: const ValueKey('shot'),
                child: ColoredBox(
                  color: brightness == Brightness.dark ? Colors.black : Colors.white,
                  child: Column(
                    children: [
                      for (final b in books)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 10, 28, 0),
                          child: CassetteSpine(book: b),
                        ),
                      CollectionTile(group: group),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await expectLater(find.byKey(const ValueKey('shot')), matchesGoldenFile('goldens/spines_${brightness.name}.png'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    });
  }
}

/// A 300×300 cover of diagonal teal and yellow stripes, like the test
/// book's.
Future<Uint8List> _stripedCover() async {
  const size = 300.0;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(const Color(0xFF1F8A70), BlendMode.src);
  final yellow = Paint()
    ..color = const Color(0xFFF2C94C)
    ..strokeWidth = 18;
  for (var x = -size; x < size * 2; x += 40) {
    canvas.drawLine(Offset(x, size), Offset(x + size, 0), yellow);
  }
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}
