import 'dart:typed_data';

import 'package:cassette/ui/cassette/cassette_shapes.dart';
import 'package:cassette/ui/cassette/cassette_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// A 1x1 PNG.
final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, //
  0x1F, 0x15, 0xC4, 0x89, 0, 0, 0, 13, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0, 0x1F, 0, 5, 0, 1, //
  0xFF, 0x89, 0x99, 0x3D, 0x1D, 0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  final key = GlobalKey<CassetteViewState>();

  Widget cassette(
          {bool playing = false, double speed = 1, CassetteStyle style = CassetteStyle.classic, ImageProvider? cover, int bounce = 0, double? fps}) =>
      MaterialApp(
        home: Center(
          child: CassetteView(
              key: key, isPlaying: playing, speed: speed, style: style, cover: cover, bounceTrigger: bounce, reelFps: fps),
        ),
      );

  testWidgets('reels turn once every 2 s at 1x, faster at higher speed', (tester) async {
    await tester.pumpWidget(cassette(playing: true));
    await tester.pump(const Duration(milliseconds: 500));
    expect(key.currentState!.spin.value, closeTo(0.25, 0.01));

    await tester.pumpWidget(cassette(playing: true, speed: 2));
    final before = key.currentState!.spin.value;
    await tester.pump(const Duration(milliseconds: 250));
    expect(key.currentState!.spin.value - before, closeTo(0.25, 0.01));
  });

  testWidgets('changing speed keeps the reel angle', (tester) async {
    await tester.pumpWidget(cassette(playing: true));
    await tester.pump(const Duration(milliseconds: 700));
    final before = key.currentState!.spin.value;
    await tester.pumpWidget(cassette(playing: true, speed: 3));
    await tester.pump();
    expect(key.currentState!.spin.value, closeTo(before, 0.001));
  });

  testWidgets('a frame-rate cap turns the reels at the same speed without a ticker', (tester) async {
    await tester.pumpWidget(cassette(playing: true, fps: 30));
    await tester.pumpAndSettle(); // the play bounce
    final start = key.currentState!.spin.value;
    expect(key.currentState!.spin.isAnimating, isFalse, reason: 'driven by a timer, not the display');
    expect(key.currentState!.isSpinning, isTrue);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(microseconds: 16667));
    }
    // 1 s at 1x is half a turn, whatever the frame rate.
    expect((key.currentState!.spin.value - start) % 1, closeTo(0.5, 0.001));

    await tester.pumpWidget(cassette(playing: false, fps: 30));
    await tester.pumpAndSettle();
    expect(key.currentState!.isSpinning, isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('reels stop while the app is hidden and resume when shown', (tester) async {
    await tester.pumpWidget(cassette(playing: true, fps: 30));
    expect(key.currentState!.isSpinning, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(key.currentState!.isSpinning, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(key.currentState!.isSpinning, isTrue);
    await tester.pumpWidget(cassette());
    await tester.pumpAndSettle();
  });

  testWidgets('paused: the bounce settles and then no frames are scheduled', (tester) async {
    await tester.pumpWidget(cassette(playing: true));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isTrue);

    await tester.pumpWidget(cassette(playing: false));
    expect(key.currentState!.sag.isAnimating, isTrue, reason: 'pausing bounces the window');
    final angle = key.currentState!.spin.value;
    final frames = await tester.pumpAndSettle();
    expect(frames, lessThan(200), reason: 'the spring settles in a few seconds at most');
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(key.currentState!.sag.value, closeTo(0, 0.5));
    expect(key.currentState!.spin.value, angle, reason: 'reels stay where they stopped');
  });

  testWidgets('a bounce trigger bounces without changing playback', (tester) async {
    await tester.pumpWidget(cassette());
    await tester.pumpWidget(cassette(bounce: 1));
    expect(key.currentState!.sag.value, CassetteGeometry.bounceSag);
    expect(key.currentState!.spin.isAnimating, isFalse);
    await tester.pumpAndSettle();
  });

  testWidgets('every style builds, with and without a cover', (tester) async {
    for (final style in CassetteStyle.values) {
      for (final cover in [null, MemoryImage(_png)]) {
        await tester.pumpWidget(cassette(style: style, cover: cover));
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(CassetteView)), CassetteGeometry.shellSize);
      }
    }
  });

  // Path.getBounds() includes curve control points, so trace the outline.
  Rect tightBounds(Path path) {
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d <= m.length; d += 0.25) {
        final o = m.getTangentForOffset(d)!.position;
        l = l < o.dx ? l : o.dx;
        t = t < o.dy ? t : o.dy;
        r = r > o.dx ? r : o.dx;
        b = b > o.dy ? b : o.dy;
      }
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  test('window shape: flat at rest, bottom drops by the sag', () {
    const rect = Rect.fromLTWH(0, 0, 248, 114);
    final rest = tightBounds(bounceWindowPath(rect, 0));
    expect(rest.left, closeTo(0, 0.5));
    expect(rest.right, closeTo(248, 0.5));
    expect(rest.top, closeTo(0, 0.5));
    expect(rest.bottom, closeTo(114, 0.5));
    final sagged = tightBounds(bounceWindowPath(rect, 14));
    expect(sagged.bottom, closeTo(128, 0.5));
    expect(sagged.left, closeTo(0, 0.5), reason: 'only the bottom moves');
    expect(sagged.right, closeTo(248, 0.5));
  });
}
