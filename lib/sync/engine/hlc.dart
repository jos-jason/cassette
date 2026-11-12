/// Hybrid logical clock timestamps for ordering changes between devices.
///
/// Wall-clock time alone is unreliable for "last writer wins": one device's
/// clock can be minutes ahead. An HLC follows wall time when clocks agree,
/// but never goes backwards and always moves past any timestamp it has seen,
/// so a change made after seeing another always sorts after it.
///
/// Serialized as `<millis:15>-<counter:5>-<nodeId>`, zero-padded, so plain
/// string comparison gives the correct order (handy in SQL and JSON).
class Hlc implements Comparable<Hlc> {
  const Hlc(this.millis, this.counter, this.nodeId)
      : assert(counter >= 0 && counter <= maxCounter);

  /// The earliest possible timestamp, for "never changed".
  const Hlc.zero(this.nodeId)
      : millis = 0,
        counter = 0;

  static const maxCounter = 99999;

  /// Refuse remote timestamps further than this ahead of local wall time,
  /// so one broken clock can't drag every device into the future.
  static const maxDrift = Duration(hours: 1);

  final int millis;
  final int counter;
  final String nodeId;

  /// Parses [toString] output. Throws [FormatException] on bad input.
  factory Hlc.parse(String value) {
    final first = value.indexOf('-');
    final second = first < 0 ? -1 : value.indexOf('-', first + 1);
    if (first < 0 || second < 0) throw FormatException('Invalid HLC', value);
    return Hlc(
      int.parse(value.substring(0, first)),
      int.parse(value.substring(first + 1, second)),
      value.substring(second + 1),
    );
  }

  /// The timestamp for a new local change made at wall time [now].
  Hlc send(DateTime now) {
    final wall = now.millisecondsSinceEpoch;
    if (wall > millis) return Hlc(wall, 0, nodeId);
    return _bump(millis, counter + 1);
  }

  /// This clock after observing [remote], at local wall time [now].
  /// Keeps this clock's [nodeId].
  Hlc receive(Hlc remote, DateTime now) {
    final wall = now.millisecondsSinceEpoch;
    if (remote.millis - wall > maxDrift.inMilliseconds) {
      throw ClockDriftException(remote, now);
    }
    final newest = [wall, millis, remote.millis].reduce((a, b) => a > b ? a : b);
    final int next;
    if (newest == millis && newest == remote.millis) {
      next = (counter > remote.counter ? counter : remote.counter) + 1;
    } else if (newest == millis) {
      next = counter + 1;
    } else if (newest == remote.millis) {
      next = remote.counter + 1;
    } else {
      next = 0; // Wall time is ahead of both.
    }
    return _bump(newest, next);
  }

  Hlc _bump(int ms, int c) {
    // Counter overflow means >100k changes in one millisecond; roll into
    // the next millisecond rather than fail.
    if (c > maxCounter) return Hlc(ms + 1, 0, nodeId);
    return Hlc(ms, c, nodeId);
  }

  @override
  int compareTo(Hlc other) {
    if (millis != other.millis) return millis.compareTo(other.millis);
    if (counter != other.counter) return counter.compareTo(other.counter);
    return nodeId.compareTo(other.nodeId);
  }

  bool operator >(Hlc other) => compareTo(other) > 0;
  bool operator <(Hlc other) => compareTo(other) < 0;

  @override
  bool operator ==(Object other) => other is Hlc && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(millis, counter, nodeId);

  @override
  String toString() =>
      '${millis.toString().padLeft(15, '0')}-${counter.toString().padLeft(5, '0')}-$nodeId';
}

class ClockDriftException implements Exception {
  ClockDriftException(this.remote, this.now);

  final Hlc remote;
  final DateTime now;

  @override
  String toString() =>
      'ClockDriftException: remote time ${DateTime.fromMillisecondsSinceEpoch(remote.millis)} '
      'is more than ${Hlc.maxDrift.inMinutes} minutes ahead of local time $now';
}
