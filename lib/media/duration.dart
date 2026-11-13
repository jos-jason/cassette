import 'dart:io';
import 'dart:typed_data';

import 'byte_source.dart';
import 'id3/tag.dart';
import 'mp4/boxes.dart';

/// The audio formats Cassette imports (decision D4).
enum AudioFormat { mp4, mp3 }

/// Recognises an audio file from its first bytes, not its name.
Future<AudioFormat?> detectFormat(ByteSource src) async {
  final head = await src.read(0, 12);
  if (head.length >= 8 && String.fromCharCodes(head.sublist(4, 8)) == 'ftyp') return AudioFormat.mp4;
  if (head.length >= 3 && String.fromCharCodes(head.sublist(0, 3)) == 'ID3') return AudioFormat.mp3;
  if (head.length >= 4 && _Mp3Frame.parse(head, 0) != null) return AudioFormat.mp3;
  return null;
}

Future<Duration?> readDuration(File file) async {
  final src = await FileByteSource.open(file);
  try {
    return await readDurationFrom(src);
  } finally {
    await src.close();
  }
}

/// How long the audio plays, read from the file's headers (no decoding):
/// `mvhd` for MP4; for MP3 the Xing/Info or VBRI frame count, else an
/// estimate from the bitrate. Null when the file isn't recognised.
Future<Duration?> readDurationFrom(ByteSource src) async {
  return switch (await detectFormat(src)) {
    AudioFormat.mp4 => _mp4Duration(src),
    AudioFormat.mp3 => _mp3Duration(src),
    null => null,
  };
}

// MARK: MP4

Future<Duration?> _mp4Duration(ByteSource src) async {
  final moov = await readMoov(src);
  final mvhd = firstOf(children(moov, 0, moov.length), 'mvhd');
  if (mvhd == null) return null;
  final c = payloadCursor(moov, mvhd);
  final version = c.u8();
  c.skip(3); // flags
  final int timescale, duration;
  if (version == 1) {
    c.skip(16); // creation, modification
    timescale = c.u32();
    duration = c.u64();
  } else {
    c.skip(8);
    timescale = c.u32();
    duration = c.u32();
  }
  if (timescale == 0) return null;
  return Duration(microseconds: (duration * 1e6 / timescale).round());
}

// MARK: MP3

Future<Duration?> _mp3Duration(ByteSource src) async {
  // Skip the ID3v2 tag (and its footer, if any), then find the first frame.
  var start = 0;
  final header = await src.read(0, 10);
  if (header.length == 10 && String.fromCharCodes(header.sublist(0, 3)) == 'ID3') {
    start = 10 + syncsafe(header, 6) + (header[5] & 0x10 != 0 ? 10 : 0);
  }

  // Look for two consecutive valid frame headers, so stray 0xFF bytes in
  // padding or a broken tag aren't mistaken for audio.
  const window = 256 * 1024;
  final buf = await src.read(start, window);
  _Mp3Frame? first;
  var at = 0;
  for (var i = 0; i + 4 <= buf.length; i++) {
    final f = _Mp3Frame.parse(buf, i);
    if (f == null) continue;
    final next = i + f.length;
    if (next + 4 > buf.length || _Mp3Frame.parse(buf, next)?.sameStreamAs(f) == true) {
      first = f;
      at = i;
      break;
    }
  }
  if (first == null) return null;
  final frameStart = start + at;

  // Xing / Info (LAME) or VBRI header in the first frame: exact frame count.
  final frame = Uint8List.sublistView(buf, at, (at + first.length).clamp(0, buf.length));
  final xing = 4 + first.sideInfoLength;
  if (frame.length >= xing + 8) {
    final tag = String.fromCharCodes(frame.sublist(xing, xing + 4));
    if (tag == 'Xing' || tag == 'Info') {
      final flags = ByteData.sublistView(frame, xing + 4, xing + 8).getUint32(0);
      if (flags & 1 != 0 && frame.length >= xing + 12) {
        final frames = ByteData.sublistView(frame, xing + 8, xing + 12).getUint32(0);
        return _framesToDuration(frames, first);
      }
    }
  }
  if (frame.length >= 36 + 18 && String.fromCharCodes(frame.sublist(36, 40)) == 'VBRI') {
    final frames = ByteData.sublistView(frame, 36 + 14, 36 + 18).getUint32(0);
    return _framesToDuration(frames, first);
  }

  // Constant bitrate: audio bytes over bytes per second. An ID3v1 tag, if
  // present, is the last 128 bytes.
  var end = src.length;
  if (end >= 128) {
    final tail = await src.read(end - 128, 3);
    if (String.fromCharCodes(tail) == 'TAG') end -= 128;
  }
  final bytes = end - frameStart;
  if (bytes <= 0 || first.bitrate == 0) return null;
  return Duration(microseconds: (bytes * 8 * 1e6 / first.bitrate).round());
}

Duration _framesToDuration(int frames, _Mp3Frame f) =>
    Duration(microseconds: (frames * f.samplesPerFrame * 1e6 / f.sampleRate).round());

class _Mp3Frame {
  _Mp3Frame(this.version, this.layer, this.bitrate, this.sampleRate, this.padding, this.mono);

  /// 1, 2, or 25 for MPEG 2.5.
  final int version;
  final int layer;

  /// Bits per second.
  final int bitrate;
  final int sampleRate;
  final int padding;
  final bool mono;

  static const _bitrates = {
    '1-1': [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448],
    '1-2': [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384],
    '1-3': [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320],
    '2-1': [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],
    '2-2': [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
    '2-3': [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
  };
  static const _sampleRates = {
    1: [44100, 48000, 32000],
    2: [22050, 24000, 16000],
    25: [11025, 12000, 8000],
  };

  static _Mp3Frame? parse(Uint8List b, int i) {
    if (i + 4 > b.length || b[i] != 0xFF || b[i + 1] & 0xE0 != 0xE0) return null;
    final version = switch ((b[i + 1] >> 3) & 3) { 0 => 25, 2 => 2, 3 => 1, _ => 0 };
    final layer = switch ((b[i + 1] >> 1) & 3) { 1 => 3, 2 => 2, 3 => 1, _ => 0 };
    final bitrateIndex = b[i + 2] >> 4, rateIndex = (b[i + 2] >> 2) & 3;
    if (version == 0 || layer == 0 || bitrateIndex == 0 || bitrateIndex == 15 || rateIndex == 3) return null;
    final table = _bitrates['${version == 1 ? 1 : 2}-$layer']!;
    return _Mp3Frame(version, layer, table[bitrateIndex] * 1000, _sampleRates[version]![rateIndex], (b[i + 2] >> 1) & 1,
        b[i + 3] >> 6 == 3);
  }

  int get samplesPerFrame => layer == 1 ? 384 : (layer == 3 && version != 1 ? 576 : 1152);

  int get length => layer == 1
      ? (12 * bitrate ~/ sampleRate + padding) * 4
      : samplesPerFrame ~/ 8 * bitrate ~/ sampleRate + padding;

  /// Bytes of Layer III side information after the 4-byte header, where a
  /// Xing/Info header sits.
  int get sideInfoLength => version == 1 ? (mono ? 17 : 32) : (mono ? 9 : 17);

  bool sameStreamAs(_Mp3Frame o) => o.version == version && o.layer == layer && o.sampleRate == sampleRate;
}
