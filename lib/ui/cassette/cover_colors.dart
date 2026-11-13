import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Colors for a cassette spine, from its cover (the Swift app's
/// ColorExtractor / CoverColors).
class CoverColors {
  const CoverColors({required this.background, required this.accent});
  final Color background;
  final Color accent;

  static const fallback = CoverColors(background: Color(0xFF2E2E2E), accent: Color(0xFF808080));
}

/// Side of the square the cover is shrunk to before sampling.
const coverSampleSize = 30;

/// The Swift app's algorithm, step for step: shrink the cover to 30×30,
/// skip near-black and near-white pixels, group the rest by hue,
/// saturation and brightness (without averaging, so the color stays a
/// real one from the cover), take the most common group, and shift its
/// brightness by [intensity] (0 darker, 0.5 as is, 1 brighter).
///
/// [rgba] is 30×30 RGBA bytes.
CoverColors coverColorsFromPixels(Uint8List rgba, {double intensity = 0.5}) {
  final buckets = <_Bucket>[];
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final hsb = HSVColor.fromColor(Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]));
    final h = hsb.hue / 360, s = hsb.saturation, b = hsb.value;
    if (b < 0.02) continue;
    if (s < 0.03 && b > 0.95) continue;
    _Bucket? match;
    for (final bucket in buckets) {
      final dh = math.min((bucket.h - h).abs(), 1 - (bucket.h - h).abs());
      if (dh < 0.08 && (bucket.s - s).abs() < 0.25 && (bucket.b - b).abs() < 0.25) {
        match = bucket;
        break;
      }
    }
    match != null ? match.count++ : buckets.add(_Bucket(h, s, b));
  }
  if (buckets.isEmpty) return CoverColors.fallback;
  // Most common first; ties keep their first-seen order, as Swift's sort
  // on these values does in practice.
  final bg = buckets.reduce((a, c) => c.count > a.count ? c : a);

  final double brightness;
  if (intensity <= 0.5) {
    brightness = bg.b * (0.4 + intensity / 0.5 * 0.6);
  } else {
    final t = (intensity - 0.5) / 0.5;
    brightness = bg.b + (1 - bg.b) * t * 0.6;
  }
  final adjusted = math.min(brightness, 1.0);
  Color hsb(double h, double s, double b) => HSVColor.fromAHSV(1, h * 360, s.clamp(0, 1), b.clamp(0, 1)).toColor();

  return CoverColors(
    background: hsb(bg.h, bg.s, adjusted),
    accent: adjusted > 0.6 ? hsb(bg.h, math.min(bg.s + 0.15, 1), adjusted * 0.65) : hsb(bg.h, bg.s * 0.6, math.min(adjusted + 0.3, 1)),
  );
}

class _Bucket {
  _Bucket(this.h, this.s, this.b);
  final double h, s, b;
  int count = 1;
}

/// Decodes [file] straight to 30×30 and extracts its colors.
Future<CoverColors> coverColorsFromFile(File file, {double intensity = 0.5}) async {
  final codec = await ui.instantiateImageCodec(await file.readAsBytes(), targetWidth: coverSampleSize, targetHeight: coverSampleSize);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data == null ? CoverColors.fallback : coverColorsFromPixels(data.buffer.asUint8List(), intensity: intensity);
}
