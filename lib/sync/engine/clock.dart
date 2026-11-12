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

  Hlc tick() => _last = _last.send(_now());

  void observe(Hlc remote) => _last = _last.receive(remote, _now());
}
