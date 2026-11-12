import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio_handler.dart';

/// One measured result from [runPlaybackChecks].
class CheckResult {
  CheckResult(this.name, this.detail, {required this.ok});

  final String name;
  final String detail;
  final bool ok;

  @override
  String toString() => '[spike] ${ok ? 'PASS' : 'FAIL'}  $name: $detail';
}

/// Spike S1 measurements: seek accuracy and speed, on whatever book is
/// loaded in [handler]. Prints each result as it goes (prefix `[spike]`)
/// so runs can be read from the console.
///
/// These measure what the player *reports*. Whether the audio really is at
/// that point (a seek that reports 10:00:00 but plays 9:59:51) still needs
/// listening: the test audiobook speaks a timestamp every five minutes, so
/// after a seek to a marker the voice should start immediately.
Future<List<CheckResult>> runPlaybackChecks(
  CassetteAudioHandler handler, {
  void Function(CheckResult)? onResult,
}) async {
  final results = <CheckResult>[];
  void report(CheckResult r) {
    results.add(r);
    debugPrint(r.toString());
    onResult?.call(r);
  }

  final total = handler.duration ?? Duration.zero;
  if (total == Duration.zero) {
    report(CheckResult('duration', 'no duration reported', ok: false));
    return results;
  }
  report(CheckResult('duration', _fmt(total), ok: true));

  await handler.setSpeed(1.0);

  // Jumps in both directions across the whole file, ending near the end.
  final targets = <Duration>[
    const Duration(minutes: 5),
    total * 0.5,
    const Duration(minutes: 10),
    total - const Duration(minutes: 5),
    Duration.zero,
    total * 0.75,
    const Duration(hours: 2, minutes: 30),
  ].where((t) => t <= total).map(_roundToSecond).toList();

  for (final target in targets) {
    final watch = Stopwatch()..start();
    await handler.seek(target);
    final latency = watch.elapsedMilliseconds;
    final reportedError = (handler.position - target).inMilliseconds.abs();

    await _startPlaying(handler);
    await Future<void>.delayed(const Duration(seconds: 2));
    final advanced = handler.position - target;
    await handler.pause();

    final ok = reportedError <= 250 && latency < 1500 && advanced.inMilliseconds > 1500;
    report(CheckResult(
      'seek ${_fmt(target)}',
      'reported error ${reportedError}ms, seek took ${latency}ms, '
          'advanced ${(advanced.inMilliseconds / 1000).toStringAsFixed(2)}s in 2s of play',
      ok: ok,
    ));
  }

  // Speed: position should advance about speed × wall time.
  await handler.seek(const Duration(hours: 1));
  for (final speed in [0.75, 1.0, 1.5, 2.0, 3.0]) {
    await handler.setSpeed(speed);
    final start = handler.position;
    final watch = Stopwatch()..start();
    await _startPlaying(handler);
    await Future<void>.delayed(const Duration(seconds: 4));
    final wall = watch.elapsedMilliseconds / 1000;
    final moved = (handler.position - start).inMilliseconds / 1000;
    await handler.pause();
    final ratio = moved / wall;
    report(CheckResult(
      'speed ${speed}x',
      'audio moved ${moved.toStringAsFixed(2)}s in ${wall.toStringAsFixed(2)}s wall '
          '(ratio ${ratio.toStringAsFixed(2)})',
      ok: (ratio - speed).abs() / speed < 0.1,
    ));
  }
  await handler.setSpeed(1.0);

  final passed = results.where((r) => r.ok).length;
  debugPrint('[spike] DONE $passed/${results.length} passed');
  return results;
}

/// Starts playback without waiting: just_audio's `play()` future only
/// completes when playback stops. Waits until the player reports playing.
Future<void> _startPlaying(CassetteAudioHandler handler) async {
  unawaited(handler.play());
  if (!handler.playing) await handler.playingStream.firstWhere((p) => p);
}

Duration _roundToSecond(Duration d) => Duration(seconds: (d.inMilliseconds / 1000).round());

String _fmt(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$h:$m:$s';
}
