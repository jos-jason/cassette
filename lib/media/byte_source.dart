import 'dart:io';
import 'dart:typed_data';

/// Random-access bytes: a file on disk, or memory in tests.
///
/// The media parsers read only the few kilobytes of structure they need,
/// so a 1 GB audiobook costs no more than a small one.
abstract class ByteSource {
  int get length;
  Future<Uint8List> read(int offset, int count);
  Future<void> close();
}

class FileByteSource implements ByteSource {
  FileByteSource._(this._raf, this.length);

  static Future<FileByteSource> open(File file) async {
    final raf = await file.open();
    return FileByteSource._(raf, await raf.length());
  }

  final RandomAccessFile _raf;

  @override
  final int length;

  @override
  Future<Uint8List> read(int offset, int count) async {
    if (offset < 0 || offset >= length || count <= 0) return Uint8List(0);
    await _raf.setPosition(offset);
    return _raf.read(count > length - offset ? length - offset : count);
  }

  @override
  Future<void> close() => _raf.close();
}

class MemoryByteSource implements ByteSource {
  MemoryByteSource(this._bytes);

  final Uint8List _bytes;

  @override
  int get length => _bytes.length;

  @override
  Future<Uint8List> read(int offset, int count) async {
    if (offset < 0 || offset >= length || count <= 0) return Uint8List(0);
    final end = offset + count > length ? length : offset + count;
    return Uint8List.sublistView(_bytes, offset, end);
  }

  @override
  Future<void> close() async {}
}

/// Thrown when a file's structure is broken in a way the parser can't skip.
class MediaFormatException implements Exception {
  MediaFormatException(this.message);

  final String message;

  @override
  String toString() => 'MediaFormatException: $message';
}

/// Big-endian reads over a byte list, with bounds checks that throw
/// [MediaFormatException] instead of RangeError.
class Cursor {
  Cursor(this.bytes, [this.pos = 0]);

  final Uint8List bytes;
  int pos;

  int get remaining => bytes.length - pos;

  void _need(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw MediaFormatException('unexpected end of data (need $n at $pos of ${bytes.length})');
    }
  }

  int u8() {
    _need(1);
    return bytes[pos++];
  }

  int u16() {
    _need(2);
    final v = (bytes[pos] << 8) | bytes[pos + 1];
    pos += 2;
    return v;
  }

  int u24() {
    _need(3);
    final v = (bytes[pos] << 16) | (bytes[pos + 1] << 8) | bytes[pos + 2];
    pos += 3;
    return v;
  }

  int u32() {
    _need(4);
    final v = ByteData.sublistView(bytes, pos, pos + 4).getUint32(0);
    pos += 4;
    return v;
  }

  int u64() {
    _need(8);
    final v = ByteData.sublistView(bytes, pos, pos + 8).getUint64(0);
    pos += 8;
    return v;
  }

  Uint8List take(int n) {
    _need(n);
    final v = Uint8List.sublistView(bytes, pos, pos + n);
    pos += n;
    return v;
  }

  void skip(int n) {
    _need(n);
    pos += n;
  }

  String fourcc() => String.fromCharCodes(take(4));
}
