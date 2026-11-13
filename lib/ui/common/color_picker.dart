import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../domain/models.dart';

/// Asks for a color: hue / saturation / brightness sliders, a hex field,
/// and, when [cover] is given, "pick from cover" (tap the image), like the
/// Swift app's CoverArtColorPicker. Returns null if cancelled.
Future<Color?> showColorPicker(BuildContext context, {required String title, required Color initial, Uint8List? cover}) =>
    showModalBottomSheet<Color>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ColorPickerSheet(title: title, initial: initial, cover: cover),
    );

class _ColorPickerSheet extends StatefulWidget {
  const _ColorPickerSheet({required this.title, required this.initial, this.cover});
  final String title;
  final Color initial;
  final Uint8List? cover;

  @override
  State<_ColorPickerSheet> createState() => _ColorPickerSheetState();
}

class _ColorPickerSheetState extends State<_ColorPickerSheet> {
  late HSVColor hsv = HSVColor.fromColor(widget.initial);
  late final hex = TextEditingController(text: hexColor(widget.initial.toARGB32()));
  var fromCover = false;

  Color get color => hsv.toColor();

  void _set(HSVColor v, {bool updateHex = true}) {
    setState(() => hsv = v);
    if (updateHex) hex.text = hexColor(color.toARGB32());
  }

  @override
  void dispose() {
    hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(child: Text(widget.title, style: theme.textTheme.titleMedium)),
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: theme.colorScheme.outline),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            if (widget.cover != null)
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Sliders'), icon: Icon(Icons.tune)),
                  ButtonSegment(value: true, label: Text('From cover'), icon: Icon(Icons.colorize)),
                ],
                selected: {fromCover},
                onSelectionChanged: (v) => setState(() => fromCover = v.single),
              ),
            const SizedBox(height: 12),
            if (fromCover)
              _CoverEyedropper(bytes: widget.cover!, onPick: (c) => _set(HSVColor.fromColor(c)))
            else ...[
              _GradientSlider(
                label: 'Hue',
                value: hsv.hue / 360,
                colors: [for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor()],
                onChanged: (v) => _set(hsv.withHue(v * 360)),
              ),
              _GradientSlider(
                label: 'Saturation',
                value: hsv.saturation,
                colors: [hsv.withSaturation(0).toColor(), hsv.withSaturation(1).toColor()],
                onChanged: (v) => _set(hsv.withSaturation(v)),
              ),
              _GradientSlider(
                label: 'Brightness',
                value: hsv.value,
                colors: [Colors.black, hsv.withValue(1).toColor()],
                onChanged: (v) => _set(hsv.withValue(v)),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: hex,
              decoration: const InputDecoration(labelText: 'Hex', hintText: '#RRGGBB', border: OutlineInputBorder()),
              onChanged: (v) {
                final argb = parseHexColor(v);
                if (argb != null) _set(HSVColor.fromColor(Color(argb)), updateHex: false);
              },
            ),
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => Navigator.pop(context, color), child: const Text('Use color')),
            ]),
          ],
        ),
      ),
    );
  }
}

class _GradientSlider extends StatelessWidget {
  const _GradientSlider({required this.label, required this.value, required this.colors, required this.onChanged});
  final String label;
  final double value;
  final List<Color> colors;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 84, child: Text(label, style: Theme.of(context).textTheme.bodySmall)),
          Expanded(
            child: Stack(alignment: Alignment.center, children: [
              Container(
                height: 10,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(5), gradient: LinearGradient(colors: colors)),
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: Colors.transparent,
                  inactiveTrackColor: Colors.transparent,
                  thumbColor: Colors.white,
                ),
                child: Slider(value: value.clamp(0, 1), onChanged: onChanged, semanticFormatterCallback: (v) => '$label ${(v * 100).round()}%'),
              ),
            ]),
          ),
        ]),
      );
}

/// The cover, scaled to fit; tap or drag on it to take that pixel's color.
class _CoverEyedropper extends StatefulWidget {
  const _CoverEyedropper({required this.bytes, required this.onPick});
  final Uint8List bytes;
  final ValueChanged<Color> onPick;

  @override
  State<_CoverEyedropper> createState() => _CoverEyedropperState();
}

class _CoverEyedropperState extends State<_CoverEyedropper> {
  ui.Image? image;
  ByteData? pixels;
  Offset? touch;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // 600 px is plenty to pick from and keeps the pixel buffer small.
    final codec = await ui.instantiateImageCodec(widget.bytes, targetWidth: 600);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (!mounted) return;
    setState(() {
      image = frame.image;
      pixels = data;
    });
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  void _pick(Offset local, Size size) {
    final img = image, data = pixels;
    if (img == null || data == null) return;
    final x = (local.dx / size.width * img.width).floor().clamp(0, img.width - 1);
    final y = (local.dy / size.height * img.height).floor().clamp(0, img.height - 1);
    final i = (y * img.width + x) * 4;
    setState(() => touch = local);
    widget.onPick(Color.fromARGB(255, data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2)));
  }

  @override
  Widget build(BuildContext context) {
    final img = image;
    if (img == null) return const SizedBox(height: 240, child: Center(child: CircularProgressIndicator()));
    return Column(children: [
      Text('Tap the cover to pick a color', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 8),
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: AspectRatio(
          aspectRatio: img.width / img.height,
          child: LayoutBuilder(
            builder: (_, box) => GestureDetector(
              onPanDown: (d) => _pick(d.localPosition, box.biggest),
              onPanUpdate: (d) => _pick(d.localPosition, box.biggest),
              child: Stack(children: [
                Positioned.fill(
                  child: ClipRRect(borderRadius: BorderRadius.circular(12), child: RawImage(image: img, fit: BoxFit.fill)),
                ),
                if (touch case final t?)
                  Positioned(
                    left: t.dx - 14,
                    top: t.dy - 14,
                    child: IgnorePointer(
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3)),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}
