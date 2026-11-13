// Prints the tags import uses to group and name books, one line per file.
//
//   dart run tool/inspect_tags.dart FILE_OR_FOLDER...

import 'dart:io';

import 'package:cassette/media/metadata/metadata.dart';

Future<void> main(List<String> args) async {
  for (final arg in args) {
    final entities = FileSystemEntity.isDirectorySync(arg)
        ? Directory(arg).listSync(recursive: true).whereType<File>().toList()
        : [File(arg)];
    entities.sort((a, b) => a.path.compareTo(b.path));
    for (final f in entities) {
      if (f.path.split('/').last.startsWith('.')) continue;
      final m = await readMetadata(f).catchError((Object e) => AudioMetadata.empty);
      stdout.writeln('${f.path.substring(arg.length)}\n'
          '    album=${m.album}  title=${m.title}  artist=${m.artist}  track=${m.track}  disc=${m.disc}');
    }
  }
}
