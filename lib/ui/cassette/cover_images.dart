import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Pictures made from a cover once and kept, as the Swift app's
/// ImageCache does, instead of being worked out on every frame.

/// [file] scaled to fill [size] and blurred with a Gaussian of [sigma],
/// at one pixel per point (the blur is soft, so more is wasted work), with
/// edges fading out rather than clamped: the Swift app's
/// `ImageCache.blurredImage`. Drawn once; showing it costs a plain image
/// draw, where a live blur would be redone every frame the reels turn.
Future<ui.Image> renderBlurredCover(File file, Size size, {double sigma = 40}) async {
  final bytes = await file.readAsBytes();
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  // Decode at the size it's shown (scaled to fill), not full resolution.
  final scale = math.max(size.width / descriptor.width, size.height / descriptor.height);
  final codec = await descriptor.instantiateCodec(
    targetWidth: math.max(1, (descriptor.width * scale).ceil()),
    targetHeight: math.max(1, (descriptor.height * scale).ceil()),
  );
  final source = (await codec.getNextFrame()).image;

  final w = size.width.ceil(), h = size.height.ceil();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final dest = Offset.zero & Size(w.toDouble(), h.toDouble());
  canvas.saveLayer(dest, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.decal));
  paintImage(canvas: canvas, rect: dest, image: source, fit: BoxFit.cover, filterQuality: FilterQuality.medium);
  canvas.restore();
  final out = await recorder.endRecording().toImage(w, h);
  source.dispose();
  return out;
}

/// The average color of the 20×20 pixels at the very center of the
/// full-size cover: the Bold cassette's color, as the Swift app's
/// `extractCenterColor`.
Future<Color?> coverCenterColor(File file) async {
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  final image = (await codec.getNextFrame()).image;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    return centerColorOf(data.buffer.asUint8List(), image.width, image.height);
  } finally {
    image.dispose();
  }
}

/// [rgba] is [width]×[height] RGBA bytes.
Color? centerColorOf(List<int> rgba, int width, int height, {int sample = 20}) {
  final size = math.min(sample, math.min(width, height));
  if (size <= 0) return null;
  final x0 = width ~/ 2 - size ~/ 2, y0 = height ~/ 2 - size ~/ 2;
  var r = 0, g = 0, b = 0;
  for (var y = y0; y < y0 + size; y++) {
    for (var x = x0; x < x0 + size; x++) {
      final i = (y * width + x) * 4;
      r += rgba[i];
      g += rgba[i + 1];
      b += rgba[i + 2];
    }
  }
  final n = size * size;
  return Color.fromARGB(255, (r / n).round(), (g / n).round(), (b / n).round());
}
