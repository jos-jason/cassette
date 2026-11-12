import 'dart:convert';
import 'dart:typed_data';

import '../../domain/models.dart';
import '../byte_source.dart';
import 'mp4_chapters.dart' show decodeUtf16;

/// Chapters from an MP3's ID3v2 tag (the ID3v2 Chapter Frame Addendum):
/// `CHAP` frames hold each chapter's start time and a `TIT2` title; an
/// optional top-level `CTOC` frame gives their order.
///
/// Handles ID3v2.3 and v2.4, including tag-wide (v2.3) and per-frame
/// (v2.4) unsynchronisation and extended headers. ID3v2.2 has no chapter
/// frames.
Future<List<Chapter>> readId3Chapters(ByteSource src) async {
  final header = await src.read(0, 10);
  if (header.length < 10 || String.fromCharCodes(header.sublist(0, 3)) != 'ID3') {
    return const [];
  }
  final major = header[3];
  if (major != 3 && major != 4) return const [];
  final flags = header[5];
  final size = _syncsafe(header, 6);

  var tag = await src.read(10, size);
  if (flags & 0x80 != 0 && major == 3) tag = _removeUnsync(tag);

  final c = Cursor(tag);
  if (flags & 0x40 != 0) {
    // Extended header: v2.3 size excludes its own 4 bytes; v2.4 is
    // syncsafe and includes them.
    final extSize = major == 4 ? _syncsafe(c.take(4), 0) - 4 : c.u32();
    c.skip(extSize);
  }

  final chaps = <String, Chapter>{};
  List<String>? order;

  while (c.remaining >= 10) {
    final idBytes = c.take(4);
    if (idBytes[0] == 0) break; // Padding.
    final id = String.fromCharCodes(idBytes);
    final frameSize = major == 4 ? _syncsafe(c.take(4), 0) : c.u32();
    c.skip(1); // status flags
    final format = c.u8();
    if (frameSize > c.remaining) break;
    var body = c.take(frameSize);
    if (major == 4) {
      if (format & 0x01 != 0) body = Uint8List.sublistView(body, 4); // data length indicator
      if (format & 0x02 != 0) body = _removeUnsync(body);
    }
    if (major == 4 && format & 0x0C != 0) continue; // Compressed/encrypted: skip.
    if (major == 3 && format & 0xC0 != 0) continue;

    if (id == 'CHAP') {
      final chap = _parseChap(body, major);
      if (chap != null) chaps[chap.$1] = chap.$2;
    } else if (id == 'CTOC') {
      final toc = _parseCtoc(body);
      if (toc != null && toc.topLevel && toc.ordered) order ??= toc.children;
    }
  }

  if (order != null) {
    final ordered = [for (final id in order) if (chaps[id] != null) chaps[id]!];
    if (ordered.length == chaps.length) return ordered;
  }
  return chaps.values.toList()..sort((a, b) => a.start.compareTo(b.start));
}

(String, Chapter)? _parseChap(Uint8List body, int major) {
  final c = Cursor(body);
  final elementId = _latin1z(c);
  if (c.remaining < 16) return null;
  final startMs = c.u32();
  c.skip(12); // end time, start offset, end offset
  var title = '';
  for (final sub in _subframes(c, major)) {
    if (sub.$1 == 'TIT2') title = _textFrame(sub.$2);
  }
  return (elementId, Chapter(title: title, start: Duration(milliseconds: startMs)));
}

({bool topLevel, bool ordered, List<String> children})? _parseCtoc(Uint8List body) {
  final c = Cursor(body);
  _latin1z(c);
  if (c.remaining < 2) return null;
  final flags = c.u8();
  final count = c.u8();
  final children = [for (var i = 0; i < count && c.remaining > 0; i++) _latin1z(c)];
  return (topLevel: flags & 0x02 != 0, ordered: flags & 0x01 != 0, children: children);
}

Iterable<(String, Uint8List)> _subframes(Cursor c, int major) sync* {
  while (c.remaining >= 10) {
    final id = String.fromCharCodes(c.take(4));
    final size = major == 4 ? _syncsafe(c.take(4), 0) : c.u32();
    c.skip(2);
    if (size > c.remaining) return;
    yield (id, c.take(size));
  }
}

/// A text frame: an encoding byte, then the text.
String _textFrame(Uint8List body) {
  if (body.isEmpty) return '';
  final text = Uint8List.sublistView(body, 1);
  final value = switch (body[0]) {
    0 => latin1.decode(text),
    1 => _utf16WithBom(text),
    2 => decodeUtf16(text, bigEndian: true),
    _ => utf8.decode(text, allowMalformed: true),
  };
  // Strip terminators; v2.4 allows several null-separated values, keep the first.
  final nul = value.indexOf('\u0000');
  return (nul >= 0 ? value.substring(0, nul) : value).trim();
}

String _utf16WithBom(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: false);
  }
  return decodeUtf16(bytes, bigEndian: false);
}

/// A null-terminated ISO-8859-1 string (element IDs).
String _latin1z(Cursor c) {
  final start = c.pos;
  while (c.remaining > 0 && c.bytes[c.pos] != 0) {
    c.pos++;
  }
  final s = latin1.decode(Uint8List.sublistView(c.bytes, start, c.pos));
  if (c.remaining > 0) c.pos++; // terminator
  return s;
}

int _syncsafe(List<int> b, int at) =>
    (b[at] & 0x7F) << 21 | (b[at + 1] & 0x7F) << 14 | (b[at + 2] & 0x7F) << 7 | (b[at + 3] & 0x7F);

/// Reverses unsynchronisation: every `FF 00` becomes `FF`.
Uint8List _removeUnsync(Uint8List data) {
  final out = BytesBuilder(copy: false);
  for (var i = 0; i < data.length; i++) {
    out.addByte(data[i]);
    if (data[i] == 0xFF && i + 1 < data.length && data[i + 1] == 0x00) i++;
  }
  return out.toBytes();
}
