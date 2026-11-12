// Compares the Dart metadata reader with AVFoundation (spike S3).
//
//   swift tool/avfoundation_metadata.swift FILES... > ref.jsonl
//   dart run tool/compare_metadata.dart ref.jsonl
//
// A field AVFoundation reports must match exactly; artwork must be
// byte-identical (same SHA-256). Fields only the Dart reader finds are
// listed as extras, not failures. Exits non-zero on any mismatch.

import 'dart:convert';
import 'dart:io';

import 'package:cassette/media/metadata/metadata.dart';
import 'package:crypto/crypto.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln('usage: dart run tool/compare_metadata.dart REF.jsonl');
    exit(64);
  }
  var same = 0, different = 0;
  final extras = <String, int>{};
  for (final line in File(args.single).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final ref = jsonDecode(line) as Map<String, dynamic>;
    final path = ref['file'] as String;
    final common = (ref['common'] as Map).cast<String, String>();
    final refArt = ref['artwork'] as Map<String, dynamic>?;
    final name = path.split('/').last;

    final watch = Stopwatch()..start();
    final AudioMetadata m;
    try {
      m = await readMetadata(File(path));
    } catch (e) {
      different++;
      stdout.writeln('ERROR  $name: $e');
      continue;
    }
    final ms = watch.elapsedMilliseconds;

    // AVFoundation common key -> what the Dart reader found.
    final ours = <String, String?>{
      'title': m.title,
      'album': m.album,
      'artist': m.artist,
      'creator': m.composer,
      'genre': m.genre,
      'date': m.year,
    };
    final problems = <String>[];
    for (final MapEntry(:key, :value) in common.entries) {
      if (!ours.containsKey(key)) continue;
      if (ours[key] != value.trim()) problems.add('$key: "${ours[key]}" vs "$value"');
    }
    for (final MapEntry(:key, :value) in ours.entries) {
      if (value != null && !common.containsKey(key)) extras[key] = (extras[key] ?? 0) + 1;
    }

    final art = m.artwork;
    if ((refArt == null) != (art == null)) {
      problems.add('artwork: ${art == null ? 'none' : '${art.bytes.length} bytes'} vs '
          '${refArt == null ? 'none' : '${refArt['bytes']} bytes'}');
    } else if (art != null && sha256.convert(art.bytes).toString() != refArt!['sha256']) {
      problems.add('artwork differs: ${art.bytes.length} vs ${refArt['bytes']} bytes');
    }

    if (problems.isEmpty) {
      same++;
      stdout.writeln('same   ${ms.toString().padLeft(3)}ms  '
          '${art == null ? 'no art      ' : '${art.mimeType ?? '?'} ${(art.bytes.length / 1024).round()}KB'.padRight(12)}  $name');
    } else {
      different++;
      stdout.writeln('DIFF   $name');
      for (final p in problems) {
        stdout.writeln('         $p');
      }
    }
  }
  stdout.writeln('\n$same same, $different different');
  if (extras.isNotEmpty) stdout.writeln('Found by Dart only (not failures): $extras');
  exit(different == 0 ? 0 : 1);
}
