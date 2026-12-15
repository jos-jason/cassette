import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cassette/art/art_providers.dart';
import 'package:cassette/art/box_art_crop.dart';
import 'package:cassette/art/gemini_image_service.dart';
import 'package:cassette/art/image_key_vault.dart';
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
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A solid PNG of the given size.
Future<Uint8List> png(int w, int h) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = const Color(0xFF336699));
  final image = await recorder.endRecording().toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

http.Response reply(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, Object?> imageReply(Uint8List bytes) => {
      'candidates': [
        {
          'content': {
            'parts': [
              {'text': 'Here you go'},
              {'inlineData': {'mimeType': 'image/png', 'data': base64Encode(bytes)}},
            ],
          },
        },
      ],
    };

void main() {
  group('crop', () {
    test('keeps the middle and reaches exactly 5.5 : 1', () {
      final wide = cropRect(8000, 1000, 5.5);
      expect((wide.left, wide.top, wide.width, wide.height), (1250, 0, 5500, 1000));
      final tall = cropRect(1100, 1000, 5.5);
      expect((tall.left, tall.width, tall.height), (0, 1100, 200));
      expect(tall.top, 400);
    });

    test('an already right-shaped picture is not cut', () {
      final r = cropRect(1100, 200, 5.5);
      expect((r.left, r.top, r.width, r.height), (0, 0, 1100, 200));
    });

    testWidgets('cropToAspect returns a PNG of that shape', (tester) async {
      final src = (await tester.runAsync(() => png(800, 100)))!;
      final out = (await tester.runAsync(() => cropToAspect(src)))!;
      final codec = (await tester.runAsync(() => ui.instantiateImageCodec(out)))!;
      final frame = (await tester.runAsync(codec.getNextFrame))!;
      expect((frame.image.width, frame.image.height), (550, 100));
    });
  });

  group('Gemini service', () {
    test('asks for the wide shape with the key in a header, and returns the picture', () async {
      late http.Request seen;
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final service = GeminiImageService(client: MockClient((r) async {
        seen = r;
        return reply(imageReply(bytes));
      }));
      expect(await service.generate(apiKey: ' secret ', prompt: 'a ship'), bytes);
      expect(seen.url.path, endsWith('/models/gemini-3.1-flash-image:generateContent'));
      expect(seen.headers['x-goog-api-key'], 'secret');
      expect(seen.url.query, isEmpty, reason: 'the key must not go in the URL');
      final body = jsonDecode(seen.body) as Map<String, dynamic>;
      expect(body['contents'][0]['parts'][0]['text'], 'a ship');
      expect(body['generationConfig']['imageConfig']['aspectRatio'], '8:1');
      expect(body['generationConfig']['responseModalities'], ['IMAGE']);
    });

    Future<ImageFailure> failure(http.Response Function() make, {String key = 'k'}) async {
      final service = GeminiImageService(client: MockClient((_) async => make()));
      try {
        await service.generate(apiKey: key, prompt: 'p');
      } on ImageGenerationException catch (e) {
        return e.failure;
      }
      fail('expected a failure');
    }

    test('says what went wrong', () async {
      expect(await failure(() => reply({}), key: ' '), ImageFailure.noKey);
      expect(await failure(() => reply({'error': {'message': 'API key not valid.'}}, 400)), ImageFailure.badKey);
      expect(await failure(() => reply({'error': {'message': 'denied'}}, 403)), ImageFailure.badKey);
      expect(await failure(() => reply({'error': {'status': 'RESOURCE_EXHAUSTED'}}, 429)), ImageFailure.quota);
      expect(await failure(() => reply({'promptFeedback': {'blockReason': 'SAFETY'}})), ImageFailure.blocked);
      expect(
        await failure(() => reply({'candidates': [{'finishReason': 'IMAGE_SAFETY'}]})),
        ImageFailure.blocked,
      );
      expect(await failure(() => reply({'candidates': [{'content': {'parts': [{'text': 'no'}]}}]})), ImageFailure.noImage);
      expect(await failure(() => http.Response('<html>', 200)), ImageFailure.noImage);
      expect(await failure(() => reply({'error': {'message': 'boom'}}, 500)), ImageFailure.other);
    });

    test('a lost connection is a network failure', () async {
      final service = GeminiImageService(client: MockClient((_) async => throw const SocketException('down')));
      expect(
        service.generate(apiKey: 'k', prompt: 'p'),
        throwsA(isA<ImageGenerationException>().having((e) => e.failure, 'failure', ImageFailure.network)),
      );
    });
  });

  test('the key vault keeps, replaces and forgets the key', () async {
    final vault = MemoryImageKeyVault();
    expect(await vault.read(), isNull);
    await vault.write('a');
    await vault.write('b');
    expect(await vault.read(), 'b');
    await vault.delete();
    expect(await vault.read(), isNull);
  });

  test('the starting prompt names the book', () {
    final p = defaultBoxArtPrompt(title: 'Dune', author: 'Frank Herbert', genre: 'Sci-Fi');
    expect(p, allOf(contains('"Dune"'), contains('by Frank Herbert'), contains('Sci-Fi')));
    expect(defaultBoxArtPrompt(title: 'X'), isNot(contains(' by ')));
  });

  testWidgets('generate, preview and use fills the box art slot and the prompt', (tester) async {
    final db = CassetteDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db, SyncClock('t'));
    final tmp = Directory.systemTemp.createTempSync('box_art_test');
    addTearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });
    final book = Book(
      id: 'a',
      title: 'Dune',
      author: 'Frank Herbert',
      dateAdded: DateTime.utc(2026),
      lastInteracted: DateTime.utc(2026),
    );
    await tester.runAsync(() => repo.saveBook(book));
    SharedPreferences.setMockInitialValues({});
    final settings = (await tester.runAsync(Settings.load))!;
    final picture = (await tester.runAsync(() => png(1600, 200)))!;
    var calls = 0;
    String? sentPrompt;
    final service = GeminiImageService(client: MockClient((r) async {
      calls++;
      sentPrompt = jsonDecode(r.body)['contents'][0]['parts'][0]['text'] as String;
      return reply(imageReply(picture));
    }));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWithValue(settings),
        libraryRepositoryProvider.overrideWithValue(repo),
        fileStoreProvider.overrideWithValue(FileStore(tmp)),
        missingBooksProvider.overrideWith((ref) async => const <String>{}),
        imageKeyVaultProvider.overrideWithValue(MemoryImageKeyVault('k')),
        geminiImageServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(home: BookEditScreen(book: book)),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();

    final open = find.text('Generate Box Art with AI…');
    await tester.scrollUntilVisible(open, 300, scrollable: find.byType(Scrollable).first);
    await tester.tap(open);
    await tester.pumpAndSettle();

    expect(find.text('Generate Box Art'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Use')).onPressed, isNull, reason: 'nothing to use yet');
    expect(find.textContaining('"Dune" by Frank Herbert'), findsOneWidget, reason: 'prompt is pre-filled');

    await tester.tap(find.text('Generate'));
    for (var i = 0; i < 50 && find.text('Preview').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(calls, 1);
    expect(sentPrompt, contains('"Dune"'));
    expect(find.text('Preview'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Use'));
    await tester.pumpAndSettle();

    expect(find.text('Generate Box Art'), findsNothing);
    expect(find.text('Replace Box Art'), findsOneWidget, reason: 'the slot now holds the picture');
    expect(find.textContaining('"Dune" by Frank Herbert'), findsOneWidget, reason: 'the prompt is kept in the prompt field');
  });
}
