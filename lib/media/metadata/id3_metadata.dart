import 'dart:typed_data';

import '../byte_source.dart';
import '../id3/tag.dart';
import 'audio_metadata.dart';
import 'genres.dart';

/// Tags from an MP3's ID3v2.3 / v2.4 tag.
Future<AudioMetadata> readId3Metadata(ByteSource src) async {
  final tag = await readId3Tag(src);
  return tag == null ? AudioMetadata.empty : metadataFromId3(tag);
}

AudioMetadata metadataFromId3(Id3Tag tag) {
  return AudioMetadata(
    title: tag.text('TIT2'),
    album: tag.text('TALB'),
    artist: tag.text('TPE1'),
    albumArtist: tag.text('TPE2'),
    composer: tag.text('TCOM'),
    genre: _genre(tag.text('TCON')),
    year: tag.text('TDRC') ?? tag.text('TYER'),
    comment: _comment(tag),
    track: TrackNumber.parse(tag.text('TRCK')),
    disc: TrackNumber.parse(tag.text('TPOS')),
    artwork: _artwork(tag),
  );
}

/// TCON may be a name, a number like "(12)" or "12", or "(12)Other text".
String? _genre(String? value) {
  if (value == null) return null;
  final m = RegExp(r'^\((\d+)\)(.*)$').firstMatch(value);
  if (m != null) return clean(m.group(2)) ?? id3v1Genre(int.parse(m.group(1)!));
  final n = int.tryParse(value);
  if (n != null) return id3v1Genre(n) ?? value;
  return value;
}

/// The first COMM frame with no description (the main comment).
String? _comment(Id3Tag tag) {
  String? fallback;
  for (final f in tag.all('COMM')) {
    if (f.body.length < 5) continue;
    final c = Cursor(f.body);
    final encoding = c.u8();
    c.skip(3); // language
    final description = readTerminated(c, encoding);
    final text = clean(decodeId3String(encoding, c.take(c.remaining)).split('\u0000').first);
    if (text == null) continue;
    if (description.isEmpty) return text;
    fallback ??= text;
  }
  return fallback;
}

/// The front cover (APIC picture type 3), else the first picture.
Artwork? _artwork(Id3Tag tag) {
  Artwork? first;
  for (final f in tag.all('APIC')) {
    final c = Cursor(f.body);
    if (c.remaining < 4) continue;
    final encoding = c.u8();
    final mime = readTerminated(c, 0).toLowerCase();
    if (c.remaining < 1) continue;
    final pictureType = c.u8();
    readTerminated(c, encoding); // description
    final bytes = Uint8List.fromList(c.take(c.remaining));
    if (bytes.isEmpty) continue;
    final art = Artwork(bytes, Artwork.sniffMime(bytes) ?? _mime(mime));
    if (pictureType == 3) return art;
    first ??= art;
  }
  return first;
}

String? _mime(String m) => switch (m) {
      'image/jpeg' || 'image/jpg' || 'jpg' || 'jpeg' => 'image/jpeg',
      'image/png' || 'png' => 'image/png',
      '' => null,
      _ => m,
    };
