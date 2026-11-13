import 'package:cassette/ui/playback_shortcuts.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> calls;
  late bool loaded;
  late int buttonPresses;

  Future<void> pumpApp(WidgetTester tester, {Widget? page}) async {
    calls = [];
    loaded = true;
    buttonPresses = 0;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => PlaybackShortcuts(
          isActive: () => loaded,
          togglePlay: () => calls.add('play'),
          skipBackward: () => calls.add('back'),
          skipForward: () => calls.add('forward'),
          previousChapter: () => calls.add('previous chapter'),
          nextChapter: () => calls.add('next chapter'),
          child: child!,
        ),
        home: Scaffold(
          body:
              page ??
              Column(
                children: [
                  const TextField(),
                  TextButton(onPressed: () => buttonPresses++, child: const Text('button')),
                ],
              ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('space plays or pauses, arrows skip, with nothing focused', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(calls, ['play', 'back', 'forward']);
  });

  testWidgets('held space toggles once; held arrows keep skipping', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    expect(calls, ['play', 'forward', 'forward']);
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.windows]) {
    testWidgets('chapters with ${platform == TargetPlatform.macOS ? '⌘' : 'Ctrl'} and the arrows on ${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await pumpApp(tester);
      final (mine, theirs) = platform == TargetPlatform.macOS
          ? (LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.controlLeft)
          : (LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(mine);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(mine);
      // The other platform's modifier does nothing here.
      await tester.sendKeyDownEvent(theirs);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(theirs);
      // Shift-arrows are left alone (text selection elsewhere).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(calls, ['next chapter', 'previous chapter']);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('typing in a text field keeps space and the arrows', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(calls, isEmpty);

    // Done typing: the keys work again.
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(calls, ['play']);
  });

  testWidgets("a focused button's space presses the button", (tester) async {
    await pumpApp(tester);
    Focus.of(tester.element(find.text('button'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(buttonPresses, 1);
    expect(calls, isEmpty);
    // Arrows aren't the button's, so they still skip.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(calls, ['forward']);
  });

  testWidgets('with no book loaded the keys pass on', (tester) async {
    await pumpApp(tester);
    loaded = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(calls, isEmpty);
  });

  testWidgets('keys work on a page pushed over the first', (tester) async {
    await pumpApp(
      tester,
      page: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('second')))),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(calls, ['play']);
  });
}
