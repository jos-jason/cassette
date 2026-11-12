import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cassette/media/fingerprint.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('fingerprint_test'));
  tearDown(() => dir.delete(recursive: true));

  Future<File> write(String name, List<int> bytes) async {
    final f = File('${dir.path}/$name');
    await f.writeAsBytes(bytes);
    return f;
  }

  Uint8List randomBytes(int n, int seed) {
    final rng = Random(seed);
    return Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
  }

  test('same content gives the same fingerprint, regardless of name', () async {
    final bytes = randomBytes(3 * fingerprintSampleBytes, 1);
    final a = await fingerprintFile(await write('a.m4b', bytes));
    final b = await fingerprintFile(await write('renamed.m4b', bytes));
    expect(a, b);
    expect(a, startsWith('v1:'));
  });

  test('a change in the last megabyte changes the fingerprint', () async {
    final bytes = randomBytes(3 * fingerprintSampleBytes, 2);
    final original = await fingerprintFile(await write('a.m4b', bytes));
    bytes[bytes.length - 10] ^= 0xFF;
    expect(await fingerprintFile(await write('b.m4b', bytes)), isNot(original));
  });

  test('size is part of the fingerprint', () async {
    final bytes = randomBytes(3 * fingerprintSampleBytes, 3);
    final original = await fingerprintFile(await write('a.m4b', bytes));
    // Same head and tail, one extra byte in the middle.
    final longer = [
      ...bytes.sublist(0, bytes.length ~/ 2),
      0,
      ...bytes.sublist(bytes.length ~/ 2),
    ];
    expect(await fingerprintFile(await write('b.m4b', longer)), isNot(original));
  });

  test('small and in-between files are read exactly once', () async {
    for (final size in [0, 10, fingerprintSampleBytes, fingerprintSampleBytes + 1, 2 * fingerprintSampleBytes - 1]) {
      final bytes = randomBytes(size, size);
      final head = bytes.sublist(0, min(size, fingerprintSampleBytes));
      final tail = bytes.sublist(head.length);
      expect(await fingerprintFile(await write('f$size', bytes)), fingerprintBytes(size, head, tail),
          reason: 'size $size');
    }
  });
}
