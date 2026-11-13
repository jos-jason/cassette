import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../cassette_view.dart';

/// Spike S5: the cassette with spinning reels, plus measurements of
/// frame times while spinning and of frames scheduled while paused.
///
/// Run with `--dart-define=CASSETTE_SPIKE_AUTORUN=true` to run the checks
/// on launch; results are printed as lines starting `S5 `. Frame times
/// only mean something in profile or release mode.
class CassetteSpikeScreen extends StatefulWidget {
  const CassetteSpikeScreen({super.key, this.autorun = const bool.fromEnvironment('CASSETTE_SPIKE_AUTORUN')});
  final bool autorun;

  @override
  State<CassetteSpikeScreen> createState() => _CassetteSpikeScreenState();
}

class _CassetteSpikeScreenState extends State<CassetteSpikeScreen> {
  var playing = false;
  var speed = 1.0;
  var style = CassetteStyle.classic;
  var showCover = true;
  var bounces = 0;
  double? reelFps;

  /// Replaces the screen with one spinning reel, to measure Flutter's
  /// own per-frame cost.
  var bare = false;
  ImageProvider? cover;
  final log = <String>[];
  var running = false;

  // Live counters.
  var _frames = 0;
  final _timings = <FrameTiming>[];
  final _viewKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addPersistentFrameCallback((_) => _frames++);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    makeTestCover().then((c) {
      if (!mounted) return;
      setState(() => cover = c);
      if (widget.autorun) WidgetsBinding.instance.addPostFrameCallback((_) => runChecks());
    });
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void _onTimings(List<FrameTiming> t) => _timings.addAll(t);

  void _say(String line) {
    debugPrint('S5 $line');
    if (mounted) setState(() => log.add(line));
  }

  Future<void> _wait(double seconds) => Future<void>.delayed(Duration(milliseconds: (seconds * 1000).round()));

  /// Frames rendered and their build/raster times over [seconds].
  Future<Map<String, Object>> _measure(String phase, double seconds) async {
    _say(jsonEncode({'phase': phase, 'start': DateTime.now().millisecondsSinceEpoch}));
    // Timings arrive in batches; flush what's pending first.
    await _wait(0.2);
    _timings.clear();
    final startFrames = _frames;
    final watch = Stopwatch()..start();
    await _wait(seconds);
    final elapsed = watch.elapsedMicroseconds / 1e6;
    final frames = _frames - startFrames;
    await _wait(0.3); // let the last timings arrive
    final t = [..._timings];
    double ms(Duration d) => d.inMicroseconds / 1000;
    List<double> sorted(Iterable<double> xs) => xs.toList()..sort();
    double pct(List<double> xs, double p) => xs.isEmpty ? 0 : xs[((xs.length - 1) * p).round()];
    final build = sorted(t.map((f) => ms(f.buildDuration)));
    final raster = sorted(t.map((f) => ms(f.rasterDuration)));
    // A frame "misses" when build or raster takes longer than a 60 Hz frame.
    final missed = t.where((f) => ms(f.buildDuration) > 16.7 || ms(f.rasterDuration) > 16.7).length;
    String r(double v) => v.toStringAsFixed(2);
    final result = <String, Object>{
      'phase': phase,
      'seconds': r(elapsed),
      'frames': frames,
      'fps': r(frames / elapsed),
      'build_p50_ms': r(pct(build, 0.5)),
      'build_p99_ms': r(pct(build, 0.99)),
      'raster_p50_ms': r(pct(raster, 0.5)),
      'raster_p99_ms': r(pct(raster, 0.99)),
      'raster_max_ms': r(raster.isEmpty ? 0 : raster.last),
      'missed_60hz': missed,
    };
    _say(jsonEncode(result));
    return result;
  }

  Future<void> runChecks() async {
    if (running) return;
    setState(() {
      running = true;
      log.clear();
    });
    _say(jsonEncode({'mode': kReleaseMode ? 'release' : kProfileMode ? 'profile' : 'debug'}));

    for (final s in CassetteStyle.values) {
      setState(() {
        style = s;
        showCover = true;
        playing = true;
        speed = 1;
      });
      await _wait(1.5); // warm up shaders and the image cache
      await _measure('spin ${s.name}', 8);
    }

    setState(() => speed = 3);
    await _wait(0.5);
    await _measure('spin classic 3x', 5);

    for (final fps in [60.0, 30.0]) {
      setState(() {
        speed = 1;
        reelFps = fps;
      });
      await _wait(0.5);
      await _measure('spin classic capped ${fps.round()}', 8);
    }
    setState(() {
      reelFps = null;
      bare = true;
    });
    await _wait(1);
    await _measure('bare reel only', 8);
    setState(() {
      bare = false;
      speed = 3;
    });
    await _wait(0.5);

    // Changing speed mid-spin must not make the reels jump.
    final state = _viewKey.currentState! as CassetteViewState;
    final before = state.spin.value;
    setState(() => speed = 1.5);
    await SchedulerBinding.instance.endOfFrame;
    final after = state.spin.value;
    var jump = (after - before).abs();
    jump = math.min(jump, 1 - jump);
    // At most a couple of frames' turn at 3x: 3 turns / 2 s / 60 = 0.025.
    _say(jsonEncode({'check': 'speed change without a jump', 'jump_turns': jump.toStringAsFixed(4), 'pass': jump < 0.06}));

    // Pausing bounces the window, which must settle and then stop
    // drawing entirely.
    setState(() => playing = false);
    await SchedulerBinding.instance.endOfFrame; // let the pause reach the cassette
    final sag = state.sag;
    final settle = Stopwatch()..start();
    while (sag.isAnimating && settle.elapsedMilliseconds < 5000) {
      await SchedulerBinding.instance.endOfFrame;
    }
    _say(jsonEncode({'check': 'bounce settles', 'ms': settle.elapsedMilliseconds, 'pass': !sag.isAnimating && settle.elapsedMilliseconds > 100}));

    final paused = await _measure('paused', 10);
    _say(jsonEncode({'check': 'no frames while paused', 'frames': paused['frames'], 'pass': paused['frames'] == 0}));

    setState(() => running = false);
    _say('done');
  }

  @override
  Widget build(BuildContext context) {
    if (bare) return const ColoredBox(color: Colors.black, child: Center(child: _BareReel()));
    return Scaffold(
      appBar: AppBar(title: const Text('Cassette spike')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 16),
          Center(
            child: FittedBox(
              child: CassetteView(
                key: _viewKey,
                isPlaying: playing,
                speed: speed,
                style: style,
                cover: showCover ? cover : null,
                tint: const Color(0xFF3D6EC8),
                bounceTrigger: bounces,
                reelFps: reelFps,
              ),
            ),
          ),
          const SizedBox(height: 32),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => setState(() => playing = !playing),
                icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                label: Text(playing ? 'Pause' : 'Play'),
              ),
              OutlinedButton(onPressed: () => setState(() => bounces++), child: const Text('Bounce')),
              FilterChip(label: const Text('Cover'), selected: showCover, onSelected: (v) => setState(() => showCover = v)),
            ],
          ),
          const SizedBox(height: 16),
          SegmentedButton<CassetteStyle>(
            segments: [for (final s in CassetteStyle.values) ButtonSegment(value: s, label: Text(s.label))],
            selected: {style},
            onSelectionChanged: (v) => setState(() => style = v.single),
          ),
          Row(children: [
            Text('Speed ${speed.toStringAsFixed(2)}x'),
            Expanded(
              child: Slider(value: speed, min: 0.5, max: 3, divisions: 10, onChanged: (v) => setState(() => speed = v)),
            ),
          ]),
          SegmentedButton<double?>(
            segments: const [
              ButtonSegment(value: null, label: Text('Display')),
              ButtonSegment(value: 60.0, label: Text('60 fps')),
              ButtonSegment(value: 30.0, label: Text('30 fps')),
            ],
            selected: {reelFps},
            onSelectionChanged: (v) => setState(() => reelFps = v.single),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(onPressed: running ? null : runChecks, child: Text(running ? 'Running…' : 'Run checks')),
          const SizedBox(height: 12),
          for (final line in log) Text(line, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
        ],
      ),
    );
  }
}

/// A colourful stand-in cover (no assets needed), so the blur and image
/// costs are realistic.
Future<ImageProvider> makeTestCover() async {
  const size = 600.0;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, size, size),
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, const Offset(size, size), [const Color(0xFFC8553D), const Color(0xFF2D3E50)]),
  );
  final rng = math.Random(5);
  for (var i = 0; i < 40; i++) {
    canvas.drawCircle(
      Offset(rng.nextDouble() * size, rng.nextDouble() * size),
      20 + rng.nextDouble() * 80,
      Paint()..color = Color.fromARGB(160, rng.nextInt(256), rng.nextInt(256), rng.nextInt(256)),
    );
  }
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return MemoryImage(png!.buffer.asUint8List());
}

class _BareReel extends StatefulWidget {
  const _BareReel();
  @override
  State<_BareReel> createState() => _BareReelState();
}

class _BareReelState extends State<_BareReel> with SingleTickerProviderStateMixin {
  late final spin = AnimationController(vsync: this, duration: const Duration(seconds: 2))..repeat();

  @override
  void dispose() {
    spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
        turns: spin,
        child: RepaintBoundary(child: CustomPaint(size: const Size.square(82), painter: ReelPainter(Colors.white))),
      );
}
