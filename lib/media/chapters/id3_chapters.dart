import 'dart:convert';
import 'dart:typed_data';

import '../../domain/models.dart';
import '../byte_source.dart';
import '../id3/tag.dart';

/// Chapters from an MP3's ID3v2 tag (the ID3v2 Chapter Frame Addendum):
/// `CHAP` frames hold each chapter's start time and a `TIT2` title; an
/// optional top-level `CTOC` frame gives their order.
Future<List<Chapter>> readId3Chapters(ByteSource src) async {
  final tag = await readId3Tag(src);
  return tag == null ? const [] : chaptersFromId3(tag);
}

List<Chapter> chaptersFromId3(Id3Tag tag) {
  final chaps = <String, Chapter>{};
  List<String>? order;
  for (final f in tag.frames) {
    if (f.id == 'CHAP') {
      final chap = _parseChap(f.body, tag.major);
      if (chap != null) chaps[chap.$1] = chap.$2;
    } else if (f.id == 'CTOC') {
      final toc = _parseCtoc(f.body);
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
  for (final sub in readSubframes(c, major)) {
    if (sub.id == 'TIT2') title = decodeId3Text(sub.body);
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
