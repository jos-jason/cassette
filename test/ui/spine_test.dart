import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/ui/cassette/cover_colors.dart';
import 'package:cassette/ui/cassette/cover_images.dart';
import 'package:cassette/ui/library/cassette_spine.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 30×30 pixels: [counts] of each color, in order, then black.
Uint8List pixels(List<(int, Color)> counts) {
  final out = Uint8List(30 * 30 * 4);
  var i = 0;
  for (final (n, c) in counts) {
    for (var k = 0; k < n; k++, i++) {
      out.setAll(i * 4, [(c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round(), 255]);
    }
  }
  return out;
}

String hex(Color c) => hexColor(c.toARGB32());

void main() {
  group('cover colors', () {
    const red = Color(0xFFC0392B), blue = Color(0xFF2E86C1);

    test('the most common color wins, as itself, not an average', () {
      final c = coverColorsFromPixels(pixels([(300, blue), (500, red)]));
      expect(hex(c.background), hex(red));
    });

    test('near-black and near-white pixels are ignored', () {
      final c = coverColorsFromPixels(pixels([(100, red), (700, Colors.white)])); // the rest is black
      expect(hex(c.background), hex(red));
    });

    test('an all black-and-white cover falls back to the default grey', () {
      expect(coverColorsFromPixels(pixels([(900, Colors.white)])).background, CoverColors.fallback.background);
    });

    test('intensity darkens or brightens the same hue', () {
      final dark = HSVColor.fromColor(coverColorsFromPixels(pixels([(900, red)]), intensity: 0).background);
      final mid = HSVColor.fromColor(coverColorsFromPixels(pixels([(900, red)]), intensity: 0.5).background);
      final bright = HSVColor.fromColor(coverColorsFromPixels(pixels([(900, red)]), intensity: 1).background);
      expect(dark.value, closeTo(mid.value * 0.4, 0.01));
      expect(bright.value, closeTo(mid.value + (1 - mid.value) * 0.6, 0.01));
      expect(dark.hue, closeTo(mid.hue, 1));
    });
  });

  test('the Bold color is the average of the 20×20 center pixels only', () {
    const w = 100, h = 60;
    final px = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final inCenter = x >= 40 && x < 60 && y >= 20 && y < 40;
        final i = (y * w + x) * 4;
        // Center half red, half blue by column; everything else green.
        px.setAll(i, inCenter ? (x < 50 ? [200, 0, 0, 255] : [0, 0, 100, 255]) : [0, 255, 0, 255]);
      }
    }
    expect(hex(centerColorOf(px, w, h)!), '#640032');
  });

  testWidgets('a spine shows title, subtitle, author on two lines and the series number', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    final db = CassetteDatabase(NativeDatabase.memory());
    final tmp = Directory.systemTemp.createTempSync('spine_test');
    addTearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });
    final book = Book(
      id: 'b',
      title: 'Dune',
      subtitle: 'Book One',
      author: 'Frank Herbert',
      bookNumber: '1',
      customColorHex: '#336699',
      dateAdded: DateTime.utc(2026),
      lastInteracted: DateTime.utc(2026),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWithValue(settings),
        libraryRepositoryProvider.overrideWithValue(LibraryRepository(db, SyncClock('t'))),
        fileStoreProvider.overrideWithValue(FileStore(tmp)),
      ],
      child: MaterialApp(home: Scaffold(body: Padding(padding: const EdgeInsets.all(20), child: CassetteSpine(book: book)))),
    ));
    await tester.pump();
    for (final text in ['Dune', 'Book One', 'Frank', 'Herbert', '1']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.bySemanticsLabel('Play Dune'), findsOneWidget);
    // The box is 5.5 : 1 inside a 12 px frame.
    final box = tester.getSize(find.byType(AspectRatio));
    expect(box.width / box.height, closeTo(5.5, 0.01));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  });
}
