import 'dart:typed_data';

import '../byte_source.dart';

/// MP4 / QuickTime box ("atom") navigation, shared by the chapter and
/// metadata readers.
///
/// Box types are four bytes, decoded as Latin-1, so iTunes tags such as
/// `©nam` (0xA9 'n' 'a' 'm') appear with their © character.

/// A box's position: [payloadOffset] is just past its header.
class Mp4Box {
  Mp4Box(this.type, this.offset, this.headerSize, this.size);

  final String type;
  final int offset;
  final int headerSize;
  final int size;

  int get payloadOffset => offset + headerSize;
  int get payloadSize => size - headerSize;
  int get end => offset + size;
}

/// The moov box holds only metadata and sample tables: tens of MB at most,
/// even for 50-hour books. Refuse anything absurd rather than allocate it.
const maxMoovBytes = 256 * 1024 * 1024;

/// The `moov` box payload. Box offsets inside it are relative to its start.
Future<Uint8List> readMoov(ByteSource src) async {
  final moov = await findTopLevel(src, 'moov');
  if (moov == null) throw MediaFormatException('no moov box');
  if (moov.payloadSize > maxMoovBytes) {
    throw MediaFormatException('moov box too large (${moov.payloadSize} bytes)');
  }
  return src.read(moov.payloadOffset, moov.payloadSize);
}

/// Walks the top level of the file reading only box headers, so a large
/// `mdat` before the `moov` is skipped without being read.
Future<Mp4Box?> findTopLevel(ByteSource src, String type) async {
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
    if (t == type) return Mp4Box(t, pos, headerSize, size);
    pos += size;
  }
  return null;
}

/// The direct children of the payload in `bytes[start, end)`. Stops at the
/// first malformed box, keeping what came before it.
List<Mp4Box> children(Uint8List bytes, int start, int end) {
  final out = <Mp4Box>[];
  var pos = start;
  while (pos + 8 <= end) {
    final c = Cursor(bytes, pos);
    var size = c.u32();
    final type = c.fourcc();
    var headerSize = 8;
    if (size == 1) {
      if (pos + 16 > end) break;
      size = c.u64();
      headerSize = 16;
    } else if (size == 0) {
      size = end - pos;
    }
    if (size < headerSize || pos + size > end) break;
    out.add(Mp4Box(type, pos, headerSize, size));
    pos += size;
  }
  return out;
}

List<Mp4Box> childrenOf(Uint8List bytes, Mp4Box box) => children(bytes, box.payloadOffset, box.end);

Mp4Box? firstOf(Iterable<Mp4Box> boxes, String type) {
  for (final b in boxes) {
    if (b.type == type) return b;
  }
  return null;
}

/// Follows a box path below [parent], e.g. `['mdia', 'minf', 'stbl']`.
Mp4Box? pathOf(Uint8List bytes, Mp4Box parent, List<String> path) {
  Mp4Box? box = parent;
  for (final type in path) {
    box = firstOf(childrenOf(bytes, box!), type);
    if (box == null) return null;
  }
  return box;
}

Cursor payloadCursor(Uint8List bytes, Mp4Box box) =>
    Cursor(Uint8List.sublistView(bytes, box.payloadOffset, box.end));

Uint8List payloadBytes(Uint8List bytes, Mp4Box box) =>
    Uint8List.sublistView(bytes, box.payloadOffset, box.end);
