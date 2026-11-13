/// "8h 3m", "27m", "1m 59s", "45s". Seconds only for short lengths,
/// where dropping them would mislead (a 1:59 track isn't "1m").
String formatDuration(Duration d) {
  if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
  if (d.inMinutes >= 10) return '${d.inMinutes}m';
  if (d.inMinutes > 0) return '${d.inMinutes}m ${d.inSeconds % 60}s';
  return '${d.inSeconds}s';
}

/// "1.2 GB", "340 MB", "12 KB".
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var u = 0;
  while (v >= 1000 && u < units.length - 1) {
    v /= 1000;
    u++;
  }
  return '${v >= 100 || u == 0 ? v.round() : v.toStringAsFixed(1)} ${units[u]}';
}
