import 'dart:io';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';

/// How much of each end of the file goes into a fingerprint.
const fingerprintSampleBytes = 1024 * 1024;

/// A quick content fingerprint that recognises the same audiobook file on
/// two devices, even when it was imported separately on each.
///
/// SHA-256 over the file size plus the first and last 1 MB. Reading only
/// 2 MB keeps it fast for multi-gigabyte books; including the size and both
/// ends makes accidental matches between different files very unlikely.
/// (Upload integrity uses a full-file hash, computed separately.)
///
/// Format: `v1:<hex>`, so the scheme can change later without confusion.
Future<String> fingerprintFile(File file) async {
  final raf = await file.open();
  try {
    final size = await raf.length();
    final head = await raf.read(size < fingerprintSampleBytes ? size : fingerprintSampleBytes);
    var tail = Uint8List(0);
    if (size > fingerprintSampleBytes) {
      final tailStart = size - fingerprintSampleBytes > fingerprintSampleBytes
          ? size - fingerprintSampleBytes
          : fingerprintSampleBytes; // Don't re-read bytes already in head.
      await raf.setPosition(tailStart);
      tail = await raf.read(size - tailStart);
    }
    return fingerprintBytes(size, head, tail);
  } finally {
    await raf.close();
  }
}

/// The fingerprint computation, separated from file I/O for testing.
String fingerprintBytes(int size, List<int> head, List<int> tail) {
  final sizeBytes = ByteData(8)..setUint64(0, size);
  final output = AccumulatorSink<Digest>();
  sha256.startChunkedConversion(output)
    ..add(sizeBytes.buffer.asUint8List())
    ..add(head)
    ..add(tail)
    ..close();
  return 'v1:${output.events.single}';
}
