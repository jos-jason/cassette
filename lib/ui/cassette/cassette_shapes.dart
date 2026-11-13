import 'dart:math' as math;
import 'dart:ui';

/// Geometry of the cassette, ported from the Swift app's CassetteView.swift
/// so both apps look the same. All sizes are in logical pixels.
abstract final class CassetteGeometry {
  static const shellSize = Size(310, 170);
  static const shellRadius = 22.0;
  static const shellStroke = 4.0;

  static const windowSize = Size(248, 114);
  static const windowStroke = 3.5;

  static const reelSize = 82.0;
  static const reelOffsetX = 72.0;
  static const reelOuterStroke = 4.0;
  static const reelInnerDiameter = 50.0;
  static const reelInnerStroke = 3.5;
  static const spokeSize = Size(5, 20);
  static const spokeRadius = 3.0;
  static const spokeDistance = 16.0;

  /// One turn every 2 s at 1x, as in the Swift app.
  static const secondsPerTurn = 2.0;

  /// How far the window's bottom drops when the tape "bounces" (on play,
  /// pause, skip), before springing back.
  static const bounceSag = 14.0;

  static const coverBadgeSize = 34.0;
  static const coverBadgeRadius = 6.0;
}

/// The tape window: a stadium whose bottom edge curves down by [sag].
/// A direct port of `BounceWindowShape.path(in:)`.
Path bounceWindowPath(Rect rect, double sag) {
  final r = rect.height / 2;
  final x1 = rect.left + r, x2 = rect.right - r;
  final cx = rect.center.dx, cy = rect.center.dy;
  final top = rect.top, bottom = rect.bottom;
  const s2 = 0.7071;

  final rHx = x2 + r * s2, rHy = cy + r * s2;
  final lHx = x1 - r * s2, lHy = cy + r * s2;
  final capH = r * 0.42 + sag * 0.38;
  final apexH = (x2 - cx) * 0.30;
  final apex = Offset(cx, bottom + sag);

  // SwiftUI angles are clockwise from +x in a y-down space, the same
  // convention as Flutter's arcTo, so the angles carry over unchanged.
  double rad(double degrees) => degrees * math.pi / 180;

  return Path()
    ..moveTo(x1, top)
    ..lineTo(x2, top)
    ..arcTo(Rect.fromCircle(center: Offset(x2, cy), radius: r), rad(-90), rad(135), false)
    ..cubicTo(rHx - capH * s2, rHy + capH * s2, cx + apexH, bottom + sag, apex.dx, apex.dy)
    ..cubicTo(cx - apexH, bottom + sag, lHx + capH * s2, lHy + capH * s2, lHx, lHy)
    ..arcTo(Rect.fromCircle(center: Offset(x1, cy), radius: r), rad(135), rad(135), false)
    ..close();
}
