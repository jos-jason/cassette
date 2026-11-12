import 'dart:convert';
import 'dart:typed_data';

import 'package:cassette/domain/models.dart';
import 'package:cassette/media/byte_source.dart';
import 'package:cassette/media/chapters/chapters.dart';
import 'package:cassette/media/chapters/mp4_chapters.dart' show readNeroChapters;
import 'package:flutter_test/flutter_test.dart';

// MARK: Byte helpers

List<int> u16(int v) => [v >> 8 & 0xFF, v & 0xFF];
List<int> u32(int v) => [v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF];
List<int> u64(int v) => [...u32(v >> 32), ...u32(v & 0xFFFFFFFF)];
List<int> ascii(String s) => s.codeUnits;

List<int> box(String type, List<int> payload, {bool large = false}) => large
    ? [...u32(1), ...ascii(type), ...u64(16 + payload.length), ...payload]
    : [...u32(8 + payload.length), ...ascii(type), ...payload];

List<int> fullBox(String type, int version, List<int> payload) =>
    box(type, [version, 0, 0, 0, ...payload]);

ByteSource src(List<int> bytes) => MemoryByteSource(Uint8List.fromList(bytes));

List<(String, int)> simple(List<Chapter> chapters) =>
    [for (final c in chapters) (c.title, c.start.inMilliseconds)];

// MARK: MP4 builder

/// Builds a minimal MP4 with an audio track whose `tref/chap` points at a
/// text track holding [titles], starting at [startsMs].
List<int> mp4({
  required List<String> titles,
  required List<int> startsMs,
  bool moovFirst = false,
  bool co64 = false,
  bool version1 = false,
  int samplesPerChunk = 1,
  bool utf16 = false,
  List<int>? chpl,
  bool chapterTrack = true,
  bool largeMdat = false,
}) {
  const timescale = 600;
  final samples = [
    for (final t in titles)
      utf16
          ? [...u16(2 + t.length * 2), 0xFE, 0xFF, for (final u in t.codeUnits) ...u16(u)]
          : [...u16(utf8.encode(t).length), ...utf8.encode(t)],
  ];

  List<int> build(int mdatPayloadOffset) {
    // Chunk offsets: samples are packed in order, [samplesPerChunk] per chunk.
    final chunkOffsets = <int>[];
    var offset = mdatPayloadOffset;
    for (var i = 0; i < samples.length; i++) {
      if (i % samplesPerChunk == 0) chunkOffsets.add(offset);
      offset += samples[i].length;
    }
    final durations = [
      for (var i = 0; i < startsMs.length; i++)
        ((i + 1 < startsMs.length ? startsMs[i + 1] : startsMs[i] + 1000) - startsMs[i]) *
            timescale ~/
            1000,
    ];
    final stbl = box('stbl', [
      ...fullBox('stts', 0, [...u32(durations.length), for (final d in durations) ...[...u32(1), ...u32(d)]]),
      ...fullBox('stsz', 0, [...u32(0), ...u32(samples.length), for (final s in samples) ...u32(s.length)]),
      ...fullBox('stsc', 0, [...u32(1), ...u32(1), ...u32(samplesPerChunk), ...u32(1)]),
      if (co64)
        ...fullBox('co64', 0, [...u32(chunkOffsets.length), for (final o in chunkOffsets) ...u64(o)])
      else
        ...fullBox('stco', 0, [...u32(chunkOffsets.length), for (final o in chunkOffsets) ...u32(o)]),
    ]);
    List<int> tkhd(int id) => version1
        ? fullBox('tkhd', 1, [...u64(0), ...u64(0), ...u32(id), ...List.filled(20, 0)])
        : fullBox('tkhd', 0, [...u32(0), ...u32(0), ...u32(id), ...List.filled(20, 0)]);
    final mdhd = version1
        ? fullBox('mdhd', 1, [...u64(0), ...u64(0), ...u32(timescale), ...u64(0), 0, 0, 0, 0])
        : fullBox('mdhd', 0, [...u32(0), ...u32(0), ...u32(timescale), ...u32(0), 0, 0, 0, 0]);

    final audioTrak = box('trak', [
      ...tkhd(1),
      if (chapterTrack) ...box('tref', box('chap', u32(2))),
      ...box('mdia', [...fullBox('mdhd', 0, [...u32(0), ...u32(0), ...u32(44100), ...u32(0), 0, 0, 0, 0])]),
    ]);
    final textTrak = box('trak', [...tkhd(2), ...box('mdia', [...mdhd, ...box('minf', stbl)])]);
    return box('moov', [
      ...audioTrak,
      if (chapterTrack) ...textTrak,
      if (chpl != null) ...box('udta', chpl),
    ]);
  }

  final ftyp = box('ftyp', [...ascii('M4B '), ...u32(0)]);
  final mdatPayload = [...List.filled(64, 0xAA), for (final s in samples) ...s];
  final mdatHeader = largeMdat ? 16 : 8;
  if (moovFirst) {
    // moov's size doesn't depend on the offsets' values, so build twice.
    final moovLen = build(0).length;
    final moov = build(ftyp.length + moovLen + mdatHeader + 64);
    return [...ftyp, ...moov, ...box('mdat', mdatPayload, large: largeMdat)];
  }
  final moov = build(ftyp.length + mdatHeader + 64);
  return [...ftyp, ...box('mdat', mdatPayload, large: largeMdat), ...moov];
}

List<int> chplBox(List<(String, int)> chapters, {int version = 1}) => fullBox('chpl', version, [
      if (version != 0) ...u32(0),
      chapters.length,
      for (final (title, ms) in chapters) ...[...u64(ms * 10000), utf8.encode(title).length, ...utf8.encode(title)],
    ]);

// MARK: ID3 builder

List<int> syncsafe(int v) => [v >> 21 & 0x7F, v >> 14 & 0x7F, v >> 7 & 0x7F, v & 0x7F];

List<int> frame(int major, String id, List<int> body) =>
    [...ascii(id), ...(major == 4 ? syncsafe(body.length) : u32(body.length)), 0, 0, ...body];

List<int> tit2(int major, String title, {int encoding = 0}) => frame(major, 'TIT2', [
      encoding,
      ...switch (encoding) {
        0 => latin1.encode(title),
        1 => [0xFF, 0xFE, for (final u in title.codeUnits) ...[u & 0xFF, u >> 8]],
        _ => utf8.encode(title),
      },
    ]);

List<int> chap(int major, String id, int startMs, String title, {int encoding = 0}) =>
    frame(major, 'CHAP', [
      ...latin1.encode(id), 0,
      ...u32(startMs), ...u32(startMs + 1000), ...u32(0xFFFFFFFF), ...u32(0xFFFFFFFF),
      ...tit2(major, title, encoding: encoding),
    ]);

List<int> ctoc(int major, List<String> children, {int flags = 0x03}) => frame(major, 'CTOC', [
      ...ascii('toc'), 0, flags, children.length,
      for (final c in children) ...[...latin1.encode(c), 0],
    ]);

List<int> id3(int major, List<int> frames, {int padding = 32, int flags = 0}) {
  final body = [...frames, ...List.filled(padding, 0)];
  return [...ascii('ID3'), major, 0, flags, ...syncsafe(body.length), ...body, 0xFF, 0xFB, 0x90, 0x00];
}

void main() {
  group('MP4 chapter track', () {
    const titles = ['Opening Credits', 'Chapter 1', 'Chapter 2'];
    const starts = [0, 12500, 3600000];
    const expected = [('Opening Credits', 0), ('Chapter 1', 12500), ('Chapter 2', 3600000)];

    test('moov after mdat (typical for long books)', () async {
      expect(simple(await readChaptersFrom(src(mp4(titles: titles, startsMs: starts)))), expected);
    });

    test('moov before mdat', () async {
      expect(simple(await readChaptersFrom(src(mp4(titles: titles, startsMs: starts, moovFirst: true)))),
          expected);
    });

    test('co64 offsets, version 1 headers, 64-bit mdat size', () async {
      final file = mp4(titles: titles, startsMs: starts, co64: true, version1: true, largeMdat: true);
      expect(simple(await readChaptersFrom(src(file))), expected);
    });

    test('several samples per chunk', () async {
      final file = mp4(titles: titles, startsMs: starts, samplesPerChunk: 2);
      expect(simple(await readChaptersFrom(src(file))), expected);
    });

    test('UTF-16 titles', () async {
      final file = mp4(titles: ['Prólogo', '第一章'], startsMs: [0, 60000], utf16: true);
      expect(simple(await readChaptersFrom(src(file))), [('Prólogo', 0), ('第一章', 60000)]);
    });

    test('chapter track wins over chpl when both exist', () async {
      final file = mp4(titles: titles, startsMs: starts, chpl: chplBox([('Nero', 0)]));
      expect(simple(await readChaptersFrom(src(file))), expected);
      expect(simple(await readNeroChapters(src(file))), [('Nero', 0)]);
    });
  });

  group('MP4 Nero chpl', () {
    test('version 1 (with reserved field), sorted by start', () async {
      final file = mp4(
        titles: const [],
        startsMs: const [],
        chapterTrack: false,
        chpl: chplBox([('Two', 90000), ('One', 0)]),
      );
      expect(simple(await readChaptersFrom(src(file))), [('One', 0), ('Two', 90000)]);
    });

    test('version 0', () async {
      final file = mp4(
          titles: const [], startsMs: const [], chapterTrack: false, chpl: chplBox([('Só', 1500)], version: 0));
      expect(simple(await readChaptersFrom(src(file))), [('Só', 1500)]);
    });
  });

  group('MP4 edge cases', () {
    test('no chapters', () async {
      final file = mp4(titles: const [], startsMs: const [], chapterTrack: false);
      expect(await readChaptersFrom(src(file)), isEmpty);
    });

    test('missing moov is a format error', () async {
      final file = [...box('ftyp', ascii('M4B ')), ...box('mdat', List.filled(100, 0))];
      expect(readChaptersFrom(src(file)), throwsA(isA<MediaFormatException>()));
    });

    test('truncated file does not crash', () async {
      final file = mp4(titles: const ['A', 'B'], startsMs: const [0, 1000], moovFirst: true);
      for (final cut in [20, 60, 120, file.length - 30]) {
        await expectLater(
          readChaptersFrom(src(file.sublist(0, cut))).then((_) => null, onError: (Object e) {
            expect(e, isA<MediaFormatException>(), reason: 'cut at $cut');
          }),
          completes,
        );
      }
    });
  });

  group('ID3 CHAP', () {
    test('v2.3, sorted by start without a CTOC', () async {
      final file = id3(3, [
        ...chap(3, 'ch1', 60000, 'Chapter 2'),
        ...chap(3, 'ch0', 0, 'Chapter 1'),
      ]);
      expect(simple(await readChaptersFrom(src(file))), [('Chapter 1', 0), ('Chapter 2', 60000)]);
    });

    test('v2.4 with syncsafe frame sizes and UTF-8 titles', () async {
      final file = id3(4, [
        ...chap(4, 'a', 0, 'Kapitel Eins', encoding: 3),
        ...chap(4, 'b', 2500, 'Kapitel Zwei — Ende', encoding: 3),
      ]);
      expect(simple(await readChaptersFrom(src(file))), [('Kapitel Eins', 0), ('Kapitel Zwei — Ende', 2500)]);
    });

    test('UTF-16 titles with BOM', () async {
      final file = id3(3, chap(3, 'x', 0, 'Café', encoding: 1));
      expect(simple(await readChaptersFrom(src(file))), [('Café', 0)]);
    });

    test('ordered top-level CTOC sets the order', () async {
      final file = id3(3, [
        ...ctoc(3, ['b', 'a']),
        ...chap(3, 'a', 0, 'Listed second'),
        ...chap(3, 'b', 5000, 'Listed first'),
      ]);
      expect(simple(await readChaptersFrom(src(file))).map((c) => c.$1), ['Listed first', 'Listed second']);
    });

    test('v2.3 tag-wide unsynchronisation', () async {
      // A start time of 0xFF00 ms contains FF 00, which unsync escapes to FF 00 00.
      final frames = chap(3, 'u', 0xFF00, 'Sync');
      final escaped = <int>[];
      for (var i = 0; i < frames.length; i++) {
        escaped.add(frames[i]);
        if (frames[i] == 0xFF && (i + 1 == frames.length || frames[i + 1] == 0 || frames[i + 1] >= 0xE0)) {
          escaped.add(0);
        }
      }
      final file = id3(3, escaped, flags: 0x80);
      expect(simple(await readChaptersFrom(src(file))), [('Sync', 0xFF00)]);
    });

    test('a tag without chapters, and a file without a tag', () async {
      expect(await readChaptersFrom(src(id3(3, tit2(3, 'Just a title')))), isEmpty);
      expect(await readChaptersFrom(src([0xFF, 0xFB, 0x90, 0, ...List.filled(100, 0)])), isEmpty);
    });
  });
}
