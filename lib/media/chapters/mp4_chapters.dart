import 'dart:convert';
import 'dart:typed_data';

import '../../domain/models.dart';
import '../byte_source.dart';
import '../mp4/boxes.dart';
import '../text.dart';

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
  final moov = await readMoov(src);
  final boxes = children(moov, 0, moov.length);
  final fromTrack = await _chapterTrack(src, moov, boxes);
  return fromTrack.isNotEmpty ? fromTrack : _chpl(moov, boxes);
}

/// Only the Nero `chpl` list, ignoring any chapter track. For tests and
/// diagnostics; the app uses [readMp4Chapters].
Future<List<Chapter>> readNeroChapters(ByteSource src) async {
  final moov = await readMoov(src);
  return _chpl(moov, children(moov, 0, moov.length));
}

List<Chapter> _chpl(Uint8List moov, List<Mp4Box> boxes) {
  final udta = firstOf(boxes, 'udta');
  if (udta == null) return const [];
  final chpl = firstOf(children(moov, udta.payloadOffset, udta.end), 'chpl');
  if (chpl == null) return const [];
  return _parseChpl(Uint8List.sublistView(moov, chpl.payloadOffset, chpl.end));
}

// MARK: QuickTime chapter track

Future<List<Chapter>> _chapterTrack(ByteSource src, Uint8List moov, List<Mp4Box> boxes) async {
  final traks = boxes.where((b) => b.type == 'trak').toList();
  final byId = <int, Mp4Box>{};
  final chapterIds = <int>[];
  for (final trak in traks) {
    final tkhd = pathOf(moov, trak, ['tkhd']);
    if (tkhd == null) continue;
    final c = payloadCursor(moov, tkhd);
    final version = c.u8();
    c.skip(3); // flags
    c.skip(version == 1 ? 16 : 8); // creation + modification time
    byId[c.u32()] = trak;

    final chap = pathOf(moov, trak, ['tref', 'chap']);
    if (chap != null) {
      final ids = payloadCursor(moov, chap);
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

Future<List<Chapter>> _readTextTrack(ByteSource src, Uint8List moov, Mp4Box trak) async {
  final mdhd = pathOf(moov, trak, ['mdia', 'mdhd']);
  final stbl = pathOf(moov, trak, ['mdia', 'minf', 'stbl']);
  if (mdhd == null || stbl == null) return const [];

  final m = payloadCursor(moov, mdhd);
  final version = m.u8();
  m.skip(3);
  m.skip(version == 1 ? 16 : 8);
  final timescale = m.u32();
  if (timescale == 0) return const [];

  final tables = children(moov, stbl.payloadOffset, stbl.end);
  final stts = firstOf(tables, 'stts');
  final stsz = firstOf(tables, 'stsz');
  final stsc = firstOf(tables, 'stsc');
  final stco = firstOf(tables, 'stco') ?? firstOf(tables, 'co64');
  if (stts == null || stsz == null || stsc == null || stco == null) return const [];

  // Sample start times (in timescale units) from the time-to-sample table.
  final starts = <int>[];
  final t = payloadCursor(moov, stts)..skip(4);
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
  final z = payloadCursor(moov, stsz)..skip(4);
  final fixedSize = z.u32();
  final sampleCount = z.u32();
  final sizes = [for (var i = 0; i < sampleCount; i++) fixedSize != 0 ? fixedSize : z.u32()];

  // Chunk offsets.
  final o = payloadCursor(moov, stco)..skip(4);
  final wide = stco.type == 'co64';
  final chunkOffsets = [for (var n = o.u32(); n > 0; n--) wide ? o.u64() : o.u32()];

  // Sample-to-chunk runs: (firstChunk, samplesPerChunk), 1-based chunks.
  final s = payloadCursor(moov, stsc)..skip(4);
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
