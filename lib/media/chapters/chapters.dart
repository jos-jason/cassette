import 'dart:io';

import '../../domain/models.dart';
import '../byte_source.dart';
import 'id3_chapters.dart';
import 'mp4_chapters.dart';

export 'id3_chapters.dart' show readId3Chapters;
export 'mp4_chapters.dart' show readMp4Chapters;

/// Reads the chapters embedded in an audio file, or an empty list if it
/// has none. The format is detected from the file's contents, not its name.
///
/// Throws [MediaFormatException] for a file that claims to be MP4 or MP3
/// but is too broken to read.
Future<List<Chapter>> readChapters(File file) async {
  final src = await FileByteSource.open(file);
  try {
    return await readChaptersFrom(src);
  } finally {
    await src.close();
  }
}

Future<List<Chapter>> readChaptersFrom(ByteSource src) async {
  final head = await src.read(0, 12);
  if (head.length >= 3 && String.fromCharCodes(head.sublist(0, 3)) == 'ID3') {
    return readId3Chapters(src);
  }
  if (head.length >= 8 && String.fromCharCodes(head.sublist(4, 8)) == 'ftyp') {
    return readMp4Chapters(src);
  }
  return const [];
}
