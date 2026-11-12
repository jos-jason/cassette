import 'dart:convert';
import 'dart:typed_data';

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

/// UTF-16 with an optional BOM; little-endian when there is none (the
/// common case for BOM-less ID3 encoding 1 written by Windows tools).
String decodeUtf16WithBom(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: false);
  }
  return decodeUtf16(bytes, bigEndian: false);
}

String decodeUtf16(Uint8List bytes, {required bool bigEndian}) {
  final units = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    units.add(bigEndian ? (bytes[i] << 8) | bytes[i + 1] : (bytes[i + 1] << 8) | bytes[i]);
  }
  return String.fromCharCodes(units);
}
