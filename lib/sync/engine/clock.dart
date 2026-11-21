import 'hlc.dart';

/// This device's hybrid logical clock. Every local write takes a timestamp
/// from [tick]; the sync engine calls [observe] for every remote change.
class SyncClock {
  SyncClock(this.deviceId, {DateTime Function()? now, Hlc? last})
      : _now = now ?? DateTime.now,
        _last = last ?? Hlc.zero(deviceId);

  final String deviceId;
  final DateTime Function() _now;
  Hlc _last;

  Hlc get last => _last;

  /// This device's time.
  DateTime get now => _now();

  Hlc tick() => _last = _last.send(_now());

  void observe(Hlc remote) => _last = _last.receive(remote, _now());

  /// Moves past [stored], a timestamp saved earlier (by this device or
  /// another), without the drift check: what's already stored is kept
  /// in order even if this device's time has gone backwards.
  void catchUp(Hlc stored) {
    if (stored.millis > _last.millis || (stored.millis == _last.millis && stored.counter > _last.counter)) {
      _last = Hlc(stored.millis, stored.counter, deviceId);
    }
  }
}
