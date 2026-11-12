import 'dart:convert';
import 'dart:typed_data';

import '../byte_source.dart';
import '../text.dart';

/// One ID3v2 frame: its four-character ID and its decoded body bytes
/// (unsynchronisation and data-length indicators already removed).
class Id3Frame {
  Id3Frame(this.id, this.body);

  final String id;
  final Uint8List body;
}

/// An ID3v2.3 or v2.4 tag at the start of a file.
class Id3Tag {
  Id3Tag(this.major, this.frames);

  final int major;
  final List<Id3Frame> frames;

  Iterable<Id3Frame> all(String id) => frames.where((f) => f.id == id);

  Id3Frame? first(String id) {
    for (final f in frames) {
      if (f.id == id) return f;
    }
    return null;
  }

  /// The value of the first text frame [id], or null when absent or empty.
  String? text(String id) {
    final f = first(id);
    if (f == null) return null;
    final v = decodeId3Text(f.body);
    return v.isEmpty ? null : v;
  }
}

/// Reads the ID3v2 tag at the start of [src], or null if there isn't one
/// (or it's v2.2, which predates chapters and is rare today).
///
/// Handles tag-wide (v2.3) and per-frame (v2.4) unsynchronisation and
/// extended headers. Compressed or encrypted frames are skipped.
Future<Id3Tag?> readId3Tag(ByteSource src) async {
  final header = await src.read(0, 10);
  if (header.length < 10 || String.fromCharCodes(header.sublist(0, 3)) != 'ID3') return null;
  final major = header[3];
  if (major != 3 && major != 4) return null;
  final flags = header[5];
  final size = syncsafe(header, 6);

  var tag = await src.read(10, size);
  if (flags & 0x80 != 0 && major == 3) tag = removeUnsync(tag);

  final c = Cursor(tag);
  if (flags & 0x40 != 0) {
    // Extended header: v2.3 size excludes its own 4 bytes; v2.4 is
    // syncsafe and includes them.
    final extSize = major == 4 ? syncsafe(c.take(4), 0) - 4 : c.u32();
    c.skip(extSize);
  }

  final frames = <Id3Frame>[];
  while (c.remaining >= 10) {
    final idBytes = c.take(4);
    if (idBytes[0] == 0) break; // Padding.
    final id = String.fromCharCodes(idBytes);
    final frameSize = major == 4 ? syncsafe(c.take(4), 0) : c.u32();
    c.skip(1); // status flags
    final format = c.u8();
    if (frameSize > c.remaining) break;
    var body = c.take(frameSize);
    if (major == 4) {
      if (format & 0x0C != 0) continue; // compressed / encrypted
      if (format & 0x01 != 0 && body.length >= 4) body = Uint8List.sublistView(body, 4);
      if (format & 0x02 != 0) body = removeUnsync(body);
    } else if (format & 0xC0 != 0) {
      continue; // compressed / encrypted
    }
    frames.add(Id3Frame(id, body));
  }
  return Id3Tag(major, frames);
}

/// Sub-frames embedded in a CHAP or CTOC frame body.
Iterable<Id3Frame> readSubframes(Cursor c, int major) sync* {
  while (c.remaining >= 10) {
    final id = String.fromCharCodes(c.take(4));
    final size = major == 4 ? syncsafe(c.take(4), 0) : c.u32();
    c.skip(2);
    if (size > c.remaining) return;
    yield Id3Frame(id, c.take(size));
  }
}

/// Decodes a text frame body: an encoding byte, then the text. ID3v2.4
/// allows several null-separated values; this returns the first.
String decodeId3Text(Uint8List body) {
  if (body.isEmpty) return '';
  final value = decodeId3String(body[0], Uint8List.sublistView(body, 1));
  final nul = value.indexOf('\u0000');
  return (nul >= 0 ? value.substring(0, nul) : value).trim();
}

/// Decodes [bytes] in ID3 text encoding [encoding] (0 Latin-1, 1 UTF-16
/// with BOM, 2 UTF-16BE, 3 UTF-8).
String decodeId3String(int encoding, Uint8List bytes) => switch (encoding) {
      0 => latin1.decode(bytes),
      1 => decodeUtf16WithBom(bytes),
      2 => decodeUtf16(bytes, bigEndian: true),
      _ => utf8.decode(bytes, allowMalformed: true),
    };

/// Reads a string in [encoding] up to its terminator (one null byte, or two
/// for UTF-16) and advances past it.
String readTerminated(Cursor c, int encoding) {
  final wide = encoding == 1 || encoding == 2;
  final start = c.pos;
  var end = start;
  if (wide) {
    while (end + 1 < c.bytes.length && !(c.bytes[end] == 0 && c.bytes[end + 1] == 0)) {
      end += 2;
    }
  } else {
    while (end < c.bytes.length && c.bytes[end] != 0) {
      end++;
    }
  }
  final s = decodeId3String(encoding, Uint8List.sublistView(c.bytes, start, end));
  c.pos = (end + (wide ? 2 : 1)).clamp(0, c.bytes.length);
  return s;
}

int syncsafe(List<int> b, int at) =>
    (b[at] & 0x7F) << 21 | (b[at + 1] & 0x7F) << 14 | (b[at + 2] & 0x7F) << 7 | (b[at + 3] & 0x7F);

/// Reverses unsynchronisation: every `FF 00` becomes `FF`.
Uint8List removeUnsync(Uint8List data) {
  final out = BytesBuilder(copy: false);
  for (var i = 0; i < data.length; i++) {
    out.addByte(data[i]);
    if (data[i] == 0xFF && i + 1 < data.length && data[i + 1] == 0x00) i++;
  }
  return out.toBytes();
}
