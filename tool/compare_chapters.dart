// Compares the Dart chapter parser with AVFoundation (spike S2).
//
//   swift tool/avfoundation_chapters.swift FILES... > oracle.jsonl
//   dart run tool/compare_chapters.dart oracle.jsonl
//
// For each file in the reference output, reads chapters with the Dart parser
// and reports any difference in count, titles, or start times (> 5 ms).
// Exits non-zero if any file differs.

import 'dart:convert';
import 'dart:io';

import 'package:cassette/media/chapters/chapters.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln('usage: dart run tool/compare_chapters.dart ORACLE.jsonl');
    exit(64);
  }
  var same = 0, different = 0;
  for (final line in File(args.single).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final ref = jsonDecode(line) as Map<String, dynamic>;
    final path = ref['file'] as String;
    final expected = [
      for (final c in ref['chapters'] as List) (title: c['title'] as String, start: c['start'] as num),
    ];
    final name = path.split('/').last;
    final watch = Stopwatch()..start();
    List<({String title, double start})> actual;
    try {
      actual = [
        for (final c in await readChapters(File(path)))
          (title: c.title, start: c.start.inMicroseconds / 1e6),
      ];
    } catch (e) {
      different++;
      stdout.writeln('ERROR  $name: $e');
      continue;
    }
    final ms = watch.elapsedMilliseconds;

    final problems = <String>[];
    if (actual.length != expected.length) {
      problems.add('count ${actual.length}, expected ${expected.length}');
    }
    for (var i = 0; i < actual.length && i < expected.length; i++) {
      final a = actual[i], e = expected[i];
      if (a.title != e.title.trim()) problems.add('#${i + 1} title "${a.title}" vs "${e.title}"');
      if ((a.start - e.start).abs() > 0.005) {
        problems.add('#${i + 1} start ${a.start.toStringAsFixed(3)} vs ${e.start.toStringAsFixed(3)}');
      }
    }
    if (problems.isEmpty) {
      same++;
      stdout.writeln('same   ${expected.length.toString().padLeft(3)} chapters, ${ms}ms  $name');
    } else {
      different++;
      stdout.writeln('DIFF   $name');
      for (final p in problems.take(5)) {
        stdout.writeln('         $p');
      }
      if (problems.length > 5) stdout.writeln('         … ${problems.length - 5} more');
    }
  }
  stdout.writeln('\n$same same, $different different');
  exit(different == 0 ? 0 : 1);
}
