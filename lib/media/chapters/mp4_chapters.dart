import 'dart:convert';
import 'dart:typed_data';

import '../../domain/models.dart';
import '../byte_source.dart';

/// Chapters from MP4-family files (.m4b, .m4a, .mp4).
///
/// Two formats are in common use, and some files carry both:
/// 1. **QuickTime chapter track** (what Apple, Audible and most rippers
///    write): the audio track's `tref/chap` points at a text track whose
///    samples are the chapter titles, timed by its sample table.
/// 2. **Nero `chpl`** (older tools, ffmpeg's default): a list of start
///    times and titles in `moov/udta/chpl`.
///
/// The chapter track is preferred when present, matching AVFoundation.
Future<List<Chapter>> readMp4Chapters(ByteSource src) async {
  final moov = await _readMoov(src);
  final boxes = _children(moov, 0, moov.length);
  final fromTrack = await _chapterTrack(src, moov, boxes);
  return fromTrack.isNotEmpty ? fromTrack : _chpl(moov, boxes);
}

/// Only the Nero `chpl` list, ignoring any chapter track. For tests and
/// diagnostics; the app uses [readMp4Chapters].
Future<List<Chapter>> readNeroChapters(ByteSource src) async {
  final moov = await _readMoov(src);
  return _chpl(moov, _children(moov, 0, moov.length));
}

Future<Uint8List> _readMoov(ByteSource src) async {
  final moov = await _findTopLevel(src, 'moov');
  if (moov == null) throw MediaFormatException('no moov box');
  if (moov.payloadSize > _maxMoovBytes) {
    throw MediaFormatException('moov box too large (${moov.payloadSize} bytes)');
  }
  return src.read(moov.payloadOffset, moov.payloadSize);
}

List<Chapter> _chpl(Uint8List moov, List<_Box> boxes) {
  final udta = _first(boxes, 'udta');
  if (udta == null) return const [];
  final chpl = _first(_children(moov, udta.payloadOffset, udta.end), 'chpl');
  if (chpl == null) return const [];
  return _parseChpl(Uint8List.sublistView(moov, chpl.payloadOffset, chpl.end));
}

/// The moov box holds only metadata and sample tables; tens of MB at most,
/// even for 50-hour books. Refuse anything absurd rather than allocate it.
const _maxMoovBytes = 256 * 1024 * 1024;

/// A box's position: [payloadOffset] is just past its header.
class _Box {
  _Box(this.type, this.offset, this.headerSize, this.size);

  final String type;
  final int offset;
  final int headerSize;
  final int size;

  int get payloadOffset => offset + headerSize;
  int get payloadSize => size - headerSize;
  int get end => offset + size;
}

/// Walks the top level of the file, reading only box headers, so a large
/// `mdat` before the `moov` is skipped without being read.
Future<_Box?> _findTopLevel(ByteSource src, String type) async {
  var pos = 0;
  while (pos + 8 <= src.length) {
    final header = Cursor(await src.read(pos, 16));
    var size = header.u32();
    final t = header.fourcc();
    var headerSize = 8;
    if (size == 1) {
      size = header.u64();
      headerSize = 16;
    } else if (size == 0) {
      size = src.length - pos;
    }
    if (size < headerSize) throw MediaFormatException('bad box size $size at $pos');
    if (t == type) return _Box(t, pos, headerSize, size);
    pos += size;
  }
  return null;
}

/// The direct children of the box payload in `bytes[start, end)`.
List<_Box> _children(Uint8List bytes, int start, int end) {
  final out = <_Box>[];
  var pos = start;
  while (pos + 8 <= end) {
    final c = Cursor(bytes, pos);
    var size = c.u32();
    final type = c.fourcc();
    var headerSize = 8;
    if (size == 1) {
      size = c.u64();
      headerSize = 16;
    } else if (size == 0) {
      size = end - pos;
    }
    if (size < headerSize || pos + size > end) break; // Truncated: keep what we have.
    out.add(_Box(type, pos, headerSize, size));
    pos += size;
  }
  return out;
}

_Box? _first(List<_Box> boxes, String type) {
  for (final b in boxes) {
    if (b.type == type) return b;
  }
  return null;
}

/// Follows a box path below [parent], e.g. `['mdia', 'minf', 'stbl']`.
_Box? _path(Uint8List bytes, _Box parent, List<String> path) {
  _Box? box = parent;
  for (final type in path) {
    box = _first(_children(bytes, box!.payloadOffset, box.end), type);
    if (box == null) return null;
  }
  return box;
}

Cursor _payload(Uint8List bytes, _Box box) =>
    Cursor(Uint8List.sublistView(bytes, box.payloadOffset, box.end));

// MARK: QuickTime chapter track

Future<List<Chapter>> _chapterTrack(ByteSource src, Uint8List moov, List<_Box> boxes) async {
  final traks = boxes.where((b) => b.type == 'trak').toList();
  final byId = <int, _Box>{};
  final chapterIds = <int>[];
  for (final trak in traks) {
    final tkhd = _path(moov, trak, ['tkhd']);
    if (tkhd == null) continue;
    final c = _payload(moov, tkhd);
    final version = c.u8();
    c.skip(3); // flags
    c.skip(version == 1 ? 16 : 8); // creation + modification time
    byId[c.u32()] = trak;

    final chap = _path(moov, trak, ['tref', 'chap']);
    if (chap != null) {
      final ids = _payload(moov, chap);
      while (ids.remaining >= 4) {
        chapterIds.add(ids.u32());
      }
    }
  }

  for (final id in chapterIds) {
    final trak = byId[id];
    if (trak == null) continue;
    final chapters = await _readTextTrack(src, moov, trak);
    if (chapters.isNotEmpty) return chapters;
  }
  return const [];
}

Future<List<Chapter>> _readTextTrack(ByteSource src, Uint8List moov, _Box trak) async {
  final mdhd = _path(moov, trak, ['mdia', 'mdhd']);
  final stbl = _path(moov, trak, ['mdia', 'minf', 'stbl']);
  if (mdhd == null || stbl == null) return const [];

  final m = _payload(moov, mdhd);
  final version = m.u8();
  m.skip(3);
  m.skip(version == 1 ? 16 : 8);
  final timescale = m.u32();
  if (timescale == 0) return const [];

  final tables = _children(moov, stbl.payloadOffset, stbl.end);
  final stts = _first(tables, 'stts');
  final stsz = _first(tables, 'stsz');
  final stsc = _first(tables, 'stsc');
  final stco = _first(tables, 'stco') ?? _first(tables, 'co64');
  if (stts == null || stsz == null || stsc == null || stco == null) return const [];

  // Sample start times (in timescale units) from the time-to-sample table.
  final starts = <int>[];
  final t = _payload(moov, stts)..skip(4);
  var time = 0;
  for (var n = t.u32(); n > 0; n--) {
    final count = t.u32();
    final delta = t.u32();
    for (var i = 0; i < count; i++) {
      starts.add(time);
      time += delta;
    }
  }

  // Sample sizes.
  final z = _payload(moov, stsz)..skip(4);
  final fixedSize = z.u32();
  final sampleCount = z.u32();
  final sizes = [for (var i = 0; i < sampleCount; i++) fixedSize != 0 ? fixedSize : z.u32()];

  // Chunk offsets.
  final o = _payload(moov, stco)..skip(4);
  final wide = stco.type == 'co64';
  final chunkOffsets = [for (var n = o.u32(); n > 0; n--) wide ? o.u64() : o.u32()];

  // Sample-to-chunk runs: (firstChunk, samplesPerChunk), 1-based chunks.
  final s = _payload(moov, stsc)..skip(4);
  final runs = <({int first, int perChunk})>[];
  for (var n = s.u32(); n > 0; n--) {
    final first = s.u32();
    final perChunk = s.u32();
    s.skip(4); // sample description index
    runs.add((first: first, perChunk: perChunk));
  }

  // Each sample's file offset: walk chunks, samples packed back to back.
  final offsets = <int>[];
  for (var r = 0; r < runs.length && offsets.length < sampleCount; r++) {
    final lastChunk = r + 1 < runs.length ? runs[r + 1].first - 1 : chunkOffsets.length;
    for (var chunk = runs[r].first; chunk <= lastChunk && offsets.length < sampleCount; chunk++) {
      if (chunk - 1 >= chunkOffsets.length) break;
      var offset = chunkOffsets[chunk - 1];
      for (var i = 0; i < runs[r].perChunk && offsets.length < sampleCount; i++) {
        offsets.add(offset);
        offset += sizes[offsets.length - 1];
      }
    }
  }

  final count = [starts.length, offsets.length, sizes.length].reduce((a, b) => a < b ? a : b);
  final chapters = <Chapter>[];
  for (var i = 0; i < count; i++) {
    final sample = await src.read(offsets[i], sizes[i]);
    chapters.add(Chapter(
      title: _textSample(sample),
      start: Duration(microseconds: (starts[i] * 1000000 / timescale).round()),
    ));
  }
  return chapters;
}

/// A QuickTime text sample: a 16-bit length, then the text (UTF-8, or
/// UTF-16 with a byte-order mark), then optional modifier boxes.
String _textSample(Uint8List sample) {
  if (sample.length < 2) return '';
  final c = Cursor(sample);
  final len = c.u16();
  final text = c.take(len > c.remaining ? c.remaining : len);
  return decodeTextWithBom(text).trim();
}

// MARK: Nero chpl

List<Chapter> _parseChpl(Uint8List payload) {
  final c = Cursor(payload);
  final version = c.u8();
  c.skip(3); // flags
  if (version != 0) c.skip(4); // reserved
  final count = c.u8();
  final chapters = <Chapter>[];
  for (var i = 0; i < count && c.remaining >= 9; i++) {
    final start100ns = c.u64();
    final len = c.u8();
    final title = utf8.decode(c.take(len > c.remaining ? c.remaining : len), allowMalformed: true);
    chapters.add(Chapter(title: title.trim(), start: Duration(microseconds: start100ns ~/ 10)));
  }
  chapters.sort((a, b) => a.start.compareTo(b.start));
  return chapters;
}

/// UTF-16 when the text starts with a byte-order mark, otherwise UTF-8.
String decodeTextWithBom(Uint8List bytes) {
  if (bytes.length >= 2) {
    final bom = (bytes[0] << 8) | bytes[1];
    if (bom == 0xFEFF || bom == 0xFFFE) {
      return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: bom == 0xFEFF);
    }
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String decodeUtf16(Uint8List bytes, {required bool bigEndian}) {
  final units = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    units.add(bigEndian ? (bytes[i] << 8) | bytes[i + 1] : (bytes[i + 1] << 8) | bytes[i]);
  }
  return String.fromCharCodes(units);
}
