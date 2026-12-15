import 'dart:typed_data';
import 'dart:ui' as ui;

/// The box-art shape, as in the Swift app.
const boxArtAspect = 5.5;

/// The part of a [width] × [height] picture to keep so it is exactly
/// [aspect] wide-to-tall: cut from the middle, never stretched.
ui.Rect cropRect(int width, int height, double aspect) {
  final w = width.toDouble(), h = height.toDouble();
  if (w / h > aspect) {
    final keep = (h * aspect).roundToDouble();
    return ui.Rect.fromLTWH(((w - keep) / 2).floorToDouble(), 0, keep, h);
  }
  final keep = (w / aspect).roundToDouble();
  return ui.Rect.fromLTWH(0, ((h - keep) / 2).floorToDouble(), w, keep);
}

/// Crops a picture to [aspect] from the middle and returns it as PNG.
Future<Uint8List> cropToAspect(Uint8List bytes, {double aspect = boxArtAspect}) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final src = frame.image;
  final rect = cropRect(src.width, src.height, aspect);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    src,
    rect,
    ui.Rect.fromLTWH(0, 0, rect.width, rect.height),
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
  final out = await recorder.endRecording().toImage(rect.width.round(), rect.height.round());
  final png = await out.toByteData(format: ui.ImageByteFormat.png);
  src.dispose();
  out.dispose();
  return png!.buffer.asUint8List();
}
