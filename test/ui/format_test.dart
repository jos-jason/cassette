import 'package:cassette/ui/library/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('formatDuration', () {
    expect(formatDuration(const Duration(hours: 8, minutes: 3, seconds: 40)), '8h 3m');
    expect(formatDuration(const Duration(minutes: 27, seconds: 50)), '27m');
    expect(formatDuration(const Duration(minutes: 1, seconds: 59)), '1m 59s');
    expect(formatDuration(const Duration(seconds: 45)), '45s');
  });

  test('formatBytes', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(12400), '12.4 KB');
    expect(formatBytes(340000000), '340 MB');
    expect(formatBytes(1200000000), '1.2 GB');
  });
}
