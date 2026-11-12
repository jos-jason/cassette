import 'dart:convert';
import 'dart:typed_data';

import '../byte_source.dart';
import '../mp4/boxes.dart';
import '../text.dart';
import 'audio_metadata.dart';
import 'genres.dart';

/// Tags from MP4-family files (.m4b, .m4a): the iTunes-style item list
/// in `moov/udta/meta/ilst`, plus the ISO/3GPP `udta` boxes that Voice
/// Memos and some recorders write instead (`titl`, `date`, ...).
Future<AudioMetadata> readMp4Metadata(ByteSource src) async {
  final moov = await readMoov(src);
  final udta = firstOf(children(moov, 0, moov.length), 'udta');
  if (udta == null) return AudioMetadata.empty;
  final udtaBoxes = childrenOf(moov, udta);

  final items = <String, List<_Value>>{};
  final meta = firstOf(udtaBoxes, 'meta');
  if (meta != null) {
    // `meta` is a full box in iTunes files but a plain container in some
    // QuickTime files: if the next four bytes are a box size, not
    // version+flags, there's no header to skip.
    final payload = payloadBytes(moov, meta);
    final skip = payload.length >= 8 && Cursor(payload).u32() == 0 ? 4 : 0;
    final ilst = firstOf(children(moov, meta.payloadOffset + skip, meta.end), 'ilst');
    if (ilst != null) {
      for (final item in childrenOf(moov, ilst)) {
        items[_itemKey(moov, item)] = [
          for (final data in childrenOf(moov, item))
            if (data.type == 'data') _readData(moov, data),
        ];
      }
    }
  }

  String? text(String key) {
    for (final v in items[key] ?? const <_Value>[]) {
      final s = clean(v.text);
      if (s != null) return s;
    }
    return null;
  }

  // ISO/3GPP user-data strings: version+flags, a 16-bit packed language,
  // then UTF-8 or UTF-16 text.
  String? iso(String type) {
    final box = firstOf(udtaBoxes, type);
    if (box == null) return null;
    final p = payloadBytes(moov, box);
    if (p.length <= 6) return null;
    final s = decodeTextWithBom(Uint8List.sublistView(p, 6));
    final nul = s.indexOf('\u0000');
    return clean(nul >= 0 ? s.substring(0, nul) : s);
  }

  // Apple's `date` box (Voice Memos) is bare UTF-8, without the 3GPP
  // version/flags/language header the other ISO boxes have.
  String? bareDate() {
    final box = firstOf(udtaBoxes, 'date');
    return box == null ? null : clean(utf8.decode(payloadBytes(moov, box), allowMalformed: true));
  }

  Artwork? artwork;
  for (final v in items['covr'] ?? const <_Value>[]) {
    if (v.bytes.isEmpty) continue;
    artwork = Artwork(v.bytes, Artwork.sniffMime(v.bytes) ?? switch (v.type) {
      13 => 'image/jpeg',
      14 => 'image/png',
      _ => null,
    });
    break;
  }

  String? genre = text('©gen');
  if (genre == null) {
    // `gnre`: a 16-bit ID3v1 genre number, plus one.
    final g = items['gnre']?.firstOrNull?.bytes;
    if (g != null && g.length >= 2) genre = id3v1Genre(((g[0] << 8) | g[1]) - 1);
  }

  return AudioMetadata(
    title: text('©nam') ?? iso('titl'),
    album: text('©alb') ?? iso('albm'),
    artist: text('©ART') ?? iso('perf') ?? iso('auth'),
    albumArtist: text('aART'),
    composer: text('©wrt') ?? text('©nrt'),
    genre: genre ?? iso('gnre'),
    year: text('©day') ?? bareDate(),
    comment: text('desc') ?? text('©cmt') ?? text('ldes') ?? iso('dscp'),
    track: _pair(items['trkn']),
    disc: _pair(items['disk']),
    artwork: artwork,
  );
}

class _Value {
  _Value(this.type, this.bytes);

  /// iTunes "well-known type": 1 UTF-8, 2 UTF-16, 13 JPEG, 14 PNG, 0 binary...
  final int type;
  final Uint8List bytes;

  String? get text => switch (type) {
        1 => utf8.decode(bytes, allowMalformed: true),
        2 => decodeUtf16(bytes, bigEndian: true),
        _ => null,
      };
}

_Value _readData(Uint8List moov, Mp4Box data) {
  final c = payloadCursor(moov, data);
  if (c.remaining < 8) return _Value(0, Uint8List(0));
  final type = c.u32() & 0xFFFFFF; // high byte is a version
  c.skip(4); // locale
  return _Value(type, c.take(c.remaining));
}

/// The item's key: its box type, or for freeform `----` items the
/// `mean:name` pair (e.g. `com.apple.iTunes:ASIN`).
String _itemKey(Uint8List moov, Mp4Box item) {
  if (item.type != '----') return item.type;
  String? mean, name;
  for (final b in childrenOf(moov, item)) {
    final p = payloadBytes(moov, b);
    if (p.length < 4) continue;
    final s = utf8.decode(Uint8List.sublistView(p, 4), allowMalformed: true);
    if (b.type == 'mean') mean = s;
    if (b.type == 'name') name = s;
  }
  return '----:$mean:$name';
}

/// `trkn` / `disk` data: 2 reserved bytes, number, total (16-bit each).
TrackNumber? _pair(List<_Value>? values) {
  final b = values?.firstOrNull?.bytes;
  if (b == null || b.length < 4) return null;
  final n = (b[2] << 8) | b[3];
  if (n == 0) return null;
  final total = b.length >= 6 ? (b[4] << 8) | b[5] : 0;
  return TrackNumber(n, total == 0 ? null : total);
}
