// Shows what importing would do, without copying anything.
//
//   dart run tool/import_dry_run.dart FILE_OR_FOLDER...

import 'dart:io';

import 'package:cassette/library/import_plan.dart';
import 'package:cassette/library/import_scanner.dart';
import 'package:path/path.dart' as p;

String hms(Duration d) => '${d.inHours}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

Future<void> main(List<String> args) async {
  final watch = Stopwatch()..start();
  final scan = await scanForImport(args);
  final plan = planImport(scan.files, skipped: scan.skipped);
  stdout.writeln('Scanned ${scan.files.length} audio files in ${watch.elapsedMilliseconds} ms\n');

  for (final c in plan.clusters) {
    stdout.writeln('ASK  ${c.files.length} files look like one book (${c.sameAlbum ? 'same album tag' : 'similar names'}): '
        '"${c.title}"\n     in ${p.basename(c.folder)}/');
  }
  stdout.writeln('\nBooks if every "ask" is answered "one book":');
  for (final b in plan.books) {
    final cover = b.files.first.metadata.artwork != null ? 'embedded art' : b.coverPath != null ? 'cover: ${p.basename(b.coverPath!)}' : 'no art';
    stdout.writeln('  ${b.title}  |  ${b.author.isEmpty ? '-' : b.author}  |  ${hms(b.duration)}  |  ${b.files.length} file(s)  |  $cover');
    if (b.files.length > 1) {
      final titles = b.fileTitles;
      for (var i = 0; i < b.files.length; i++) {
        stdout.writeln('      ${i + 1}. ${titles[i]}  (${hms(b.files[i].duration)})');
      }
    }
  }
  if (plan.skipped.isNotEmpty) stdout.writeln('\nSkipped:');
  for (final s in plan.skipped) {
    stdout.writeln('  ${p.basename(s.path)}: ${s.reason.name}${s.detail == null ? '' : ' (${s.detail})'}');
  }
}
