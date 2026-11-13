/// "1:02:03" or "2:03", as the Swift app's formatTime.
String formatClock(Duration d) {
  final total = d.inSeconds.abs();
  final h = total ~/ 3600, m = total % 3600 ~/ 60, s = total % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}
