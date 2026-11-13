import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';

import 'cassette_shapes.dart';

/// The cassette styles from the Swift app (`CassetteMode`).
enum CassetteStyle {
  /// "Graphic": the cover art fills the shell, behind the outline.
  classic('Graphic'),

  /// "Standard": a plain shell with a small cover badge.
  realistic('Standard'),

  /// "Bold": like Standard, on a shell tinted from the cover.
  bold('Bold');

  const CassetteStyle(this.label);
  final String label;
}

/// The animated cassette on the Now Playing screen.
///
/// Performance rules (spike S5):
/// - The reels turn by a transform on a cached layer: their paths are
///   painted once, not every frame.
/// - The shell, cover and window are behind their own repaint boundaries,
///   so the spinning reels never repaint them.
/// - When paused, and once a bounce settles, no ticker runs, so Flutter
///   schedules no frames at all.
/// - [reelFps] can cap the frame rate while playing.
class CassetteView extends StatefulWidget {
  const CassetteView({
    super.key,
    required this.isPlaying,
    this.speed = 1.0,
    this.style = CassetteStyle.classic,
    this.cover,
    this.blurredCover,
    this.tint,
    this.bounceTrigger = 0,
    this.reelFps,
  });

  final bool isPlaying;

  /// Playback speed; the reels turn this many times faster.
  final double speed;

  final CassetteStyle style;
  final ImageProvider? cover;

  /// [cover] already blurred to fill the shell (see `cover_images.dart`).
  /// Without it the classic style blurs live, which redraws the blur on
  /// every frame the reels turn.
  final ui.Image? blurredCover;

  /// Shell color for [CassetteStyle.bold] (taken from the cover elsewhere).
  final Color? tint;

  /// Change this to make the window bounce (skip, chapter change...).
  /// Play and pause bounce on their own.
  final int bounceTrigger;

  /// Caps how often the reels redraw, to save energy. `null` follows the
  /// display (60 or 120 Hz). The reels turn slowly (half a turn a second
  /// at 1x), so 30 still looks smooth. See the S5 notes in the plan.
  final double? reelFps;

  @override
  State<CassetteView> createState() => CassetteViewState();
}

/// Public so the spike and tests can watch the animations.
class CassetteViewState extends State<CassetteView> with TickerProviderStateMixin {
  /// Reel rotation in turns, 0..1, repeating.
  late final AnimationController spin = AnimationController(vsync: this);

  /// Window sag in pixels, driven by a spring.
  late final AnimationController sag = AnimationController.unbounded(vsync: this);

  // SwiftUI's .spring(response: 0.62, dampingFraction: 0.36) as a
  // mass-spring: stiffness = (2π / response)², damping = 4π·ζ / response.
  static final _spring = SpringDescription(
    mass: 1,
    stiffness: math.pow(2 * math.pi / 0.62, 2).toDouble(),
    damping: 4 * math.pi * 0.36 / 0.62,
  );

  /// Audio keeps playing in the background for hours; the reels must not
  /// keep a timer waking the CPU while nobody can see them.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onHide: _stopSpinning,
    onShow: () {
      if (widget.isPlaying) _startSpinning();
    },
  );

  bool get _visible => switch (SchedulerBinding.instance.lifecycleState) {
        null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
        _ => false,
      };

  @override
  void initState() {
    super.initState();
    _lifecycle; // start listening
    if (widget.isPlaying) _startSpinning();
  }

  @override
  void didUpdateWidget(CassetteView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) {
      widget.isPlaying ? _startSpinning() : _stopSpinning();
      bounce();
    } else if (widget.isPlaying && (widget.speed != oldWidget.speed || widget.reelFps != oldWidget.reelFps)) {
      _startSpinning();
    }
    if (widget.bounceTrigger != oldWidget.bounceTrigger) bounce();
  }

  /// Drives the reels below the display rate (see [CassetteView.reelFps]).
  Timer? _timer;

  bool get isSpinning => spin.isAnimating || _timer != null;

  /// Both ways continue from the current angle, so changing speed
  /// mid-spin doesn't make the reels jump.
  void _startSpinning() {
    _stopSpinning();
    if (!_visible) return;
    final speed = widget.speed <= 0 ? 1.0 : widget.speed;
    final fps = widget.reelFps;
    if (fps == null) {
      spin.repeat(period: Duration(microseconds: (CassetteGeometry.secondsPerTurn * 1e6 / speed).round()));
      return;
    }
    // Setting the value of a stopped controller repaints its listeners
    // without a ticker, so frames are only drawn at this rate.
    // `tick` counts intervals elapsed, including any the timer skipped
    // while the app was busy, so the reels keep true time.
    final from = spin.value;
    final interval = Duration(microseconds: (1e6 / fps).round());
    _timer = Timer.periodic(interval, (t) {
      final seconds = t.tick * interval.inMicroseconds / 1e6;
      spin.value = (from + seconds * speed / CassetteGeometry.secondsPerTurn) % 1;
    });
  }

  void _stopSpinning() {
    spin.stop();
    _timer?.cancel();
    _timer = null;
  }

  void bounce() => sag.animateWith(SpringSimulation(_spring, CassetteGeometry.bounceSag, 0, 0));

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    spin.dispose();
    sag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final stroke = dark ? Colors.white : Colors.black;
    final windowFill = dark ? const Color(0xFF121212) : const Color(0xFFEDEDED); // white 0.07 / 0.93
    final bodyFill = (dark ? Colors.white : Colors.black).withValues(alpha: 0.04);
    final style = widget.style;
    final cover = widget.cover;
    const g = CassetteGeometry.shellSize;

    final reel = RepaintBoundary(
      child: CustomPaint(size: const Size.square(CassetteGeometry.reelSize), painter: ReelPainter(stroke)),
    );
    Widget spinningReel(double dx) => Transform.translate(
          offset: Offset(dx, 0),
          child: RotationTransition(turns: spin, child: reel),
        );

    return SizedBox.fromSize(
      size: g,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          RepaintBoundary(
            child: style == CassetteStyle.classic && cover != null
                ? _CoverBackground(cover: cover, blurred: widget.blurredCover)
                : CustomPaint(
                    size: g,
                    painter: _ShellFillPainter(style == CassetteStyle.bold ? (widget.tint ?? bodyFill) : bodyFill),
                  ),
          ),
          RepaintBoundary(child: CustomPaint(size: g, painter: _ShellOutlinePainter(stroke))),
          RepaintBoundary(
            child: CustomPaint(
              size: CassetteGeometry.windowSize,
              painter: WindowPainter(sag, stroke: stroke, fill: style == CassetteStyle.classic ? null : windowFill),
            ),
          ),
          spinningReel(-CassetteGeometry.reelOffsetX),
          spinningReel(CassetteGeometry.reelOffsetX),
          if (style != CassetteStyle.classic && cover != null) _CoverBadge(cover: cover, stroke: stroke),
        ],
      ),
    );
  }
}

// MARK: Painters

/// One reel: outer and inner rings and three rounded spokes. Painted
/// once and rotated as a layer.
class ReelPainter extends CustomPainter {
  ReelPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const geo = CassetteGeometry.reelSize;
    final c = size.center(Offset.zero);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..color = color;
    canvas.drawCircle(c, geo / 2, ring..strokeWidth = CassetteGeometry.reelOuterStroke);
    canvas.drawCircle(c, CassetteGeometry.reelInnerDiameter / 2, ring..strokeWidth = CassetteGeometry.reelInnerStroke);

    final spoke = Paint()..color = color;
    const s = CassetteGeometry.spokeSize;
    final rrect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: s.width, height: s.height),
      const Radius.circular(CassetteGeometry.spokeRadius),
    );
    for (var i = 0; i < 3; i++) {
      final a = i * 2 * math.pi / 3;
      canvas
        ..save()
        ..translate(c.dx + math.sin(a) * CassetteGeometry.spokeDistance, c.dy - math.cos(a) * CassetteGeometry.spokeDistance)
        ..rotate(a)
        ..drawRRect(rrect, spoke)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(ReelPainter old) => old.color != color;
}

/// The tape window, repainted only while its spring is moving.
class WindowPainter extends CustomPainter {
  WindowPainter(this.sag, {required this.stroke, this.fill}) : super(repaint: sag);
  final Animation<double> sag;
  final Color stroke;
  final Color? fill;

  @override
  void paint(Canvas canvas, Size size) {
    final path = bounceWindowPath(Offset.zero & size, sag.value);
    if (fill != null) canvas.drawPath(path, Paint()..color = fill!);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = CassetteGeometry.windowStroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = stroke,
    );
  }

  @override
  bool shouldRepaint(WindowPainter old) => old.stroke != stroke || old.fill != fill || old.sag != sag;
}

RRect _shellRRect(Size size) =>
    RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(CassetteGeometry.shellRadius));

class _ShellFillPainter extends CustomPainter {
  _ShellFillPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRRect(_shellRRect(size), Paint()..color = color);

  @override
  bool shouldRepaint(_ShellFillPainter old) => old.color != color;
}

class _ShellOutlinePainter extends CustomPainter {
  _ShellOutlinePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRRect(
        _shellRRect(size),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = CassetteGeometry.shellStroke
          ..color = color,
      );

  @override
  bool shouldRepaint(_ShellOutlinePainter old) => old.color != color;
}

// MARK: Cover

/// Classic style: the cover blurred to fill the shell, with the sharp
/// cover fitted to its height on top.
class _CoverBackground extends StatelessWidget {
  const _CoverBackground({required this.cover, this.blurred});
  final ImageProvider cover;
  final ui.Image? blurred;

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(CassetteGeometry.shellRadius),
        child: SizedBox.fromSize(
          size: CassetteGeometry.shellSize,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (blurred != null)
                RawImage(image: blurred, fit: BoxFit.cover)
              else
                // The Swift app's blur: sigma 40, edges fading out.
                ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.decal),
                  child: Image(image: cover, fit: BoxFit.cover),
                ),
              Image(image: cover, fit: BoxFit.fitHeight),
            ],
          ),
        ),
      );
}

class _CoverBadge extends StatelessWidget {
  const _CoverBadge({required this.cover, required this.stroke});
  final ImageProvider cover;
  final Color stroke;

  @override
  Widget build(BuildContext context) {
    const r = BorderRadius.all(Radius.circular(CassetteGeometry.coverBadgeRadius));
    return Container(
      width: CassetteGeometry.coverBadgeSize,
      height: CassetteGeometry.coverBadgeSize,
      foregroundDecoration: BoxDecoration(
        borderRadius: r,
        border: Border.all(color: stroke.withValues(alpha: 0.6), width: 2),
      ),
      child: ClipRRect(borderRadius: r, child: Image(image: cover, fit: BoxFit.cover)),
    );
  }
}
