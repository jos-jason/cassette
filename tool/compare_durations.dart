// Compares the Dart duration reader with AVFoundation.
//
//   swift tool/avfoundation_chapters.swift FILES... > ref.jsonl   (includes "duration")
//   dart run tool/compare_durations.dart ref.jsonl
//
// A file passes when the two agree within 0.5 s (enough for showing a
// book's length; playback uses the player's own duration).

import 'dart:convert';
import 'dart:io';

import 'package:cassette/media/duration.dart';

Future<void> main(List<String> args) async {
  var same = 0, different = 0;
  var worst = 0.0;
  for (final line in File(args.single).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final ref = jsonDecode(line) as Map<String, dynamic>;
    final path = ref['file'] as String, expected = (ref['duration'] as num).toDouble();
    final got = (await readDuration(File(path)))?.inMicroseconds;
    final seconds = got == null ? double.nan : got / 1e6;
    final diff = (seconds - expected).abs();
    final ok = diff <= 0.5;
    if (ok) {
      same++;
      if (diff > worst) worst = diff;
    } else {
      different++;
    }
    stdout.writeln('${ok ? 'same ' : 'DIFF '}  ${diff.toStringAsFixed(3).padLeft(8)}s  '
        '${expected.toStringAsFixed(1).padLeft(9)}s  ${path.split('/').last}');
  }
  stdout.writeln('\n$same same, $different different; largest difference among matches ${worst.toStringAsFixed(3)} s');
  exit(different == 0 ? 0 : 1);
}
