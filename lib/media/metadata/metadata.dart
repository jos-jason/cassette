import 'dart:io';

import 'package:path/path.dart' as p;

import '../byte_source.dart';
import 'audio_metadata.dart';
import 'id3_metadata.dart';
import 'mp4_metadata.dart';

export 'audio_metadata.dart';

/// Reads an audio file's tags. The format is detected from the contents,
/// not the file name. Files with no recognisable tag give
/// [AudioMetadata.empty].
Future<AudioMetadata> readMetadata(File file) async {
  final src = await FileByteSource.open(file);
  try {
    return await readMetadataFrom(src);
  } finally {
    await src.close();
  }
}

Future<AudioMetadata> readMetadataFrom(ByteSource src) async {
  final head = await src.read(0, 12);
  if (head.length >= 3 && String.fromCharCodes(head.sublist(0, 3)) == 'ID3') {
    return readId3Metadata(src);
  }
  if (head.length >= 8 && String.fromCharCodes(head.sublist(4, 8)) == 'ftyp') {
    return readMp4Metadata(src);
  }
  return AudioMetadata.empty;
}

/// Image names the Swift app looks for when a folder has no embedded art,
/// in priority order.
const folderCoverNames = ['cover', 'folder', 'front', 'artwork', 'album'];
const folderCoverExtensions = ['jpg', 'jpeg', 'png'];

/// A cover image sitting next to the audio files in [folder], using the
/// Swift app's names and order. Matches names case-insensitively, since
/// "Cover.JPG" is common and Windows/Android folders aren't case-sensitive.
Future<File?> findFolderCover(Directory folder) async {
  final byName = <String, File>{};
  await for (final entity in folder.list(followLinks: false)) {
    if (entity is File) byName[p.basename(entity.path).toLowerCase()] = entity;
  }
  for (final name in folderCoverNames) {
    for (final ext in folderCoverExtensions) {
      final f = byName['$name.$ext'];
      if (f != null) return f;
    }
  }
  return null;
}
