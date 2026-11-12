import 'dart:math';

import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/sync/engine/hlc.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

void main() {
  test('string form round-trips and sorts like the clock', () {
    final a = Hlc(1700000000000, 5, 'phone');
    expect(Hlc.parse(a.toString()), a);

    final stamps = [
      Hlc(1700000000001, 0, 'a'),
      Hlc(1700000000000, 12, 'a'),
      Hlc(1700000000000, 2, 'b'),
      Hlc(1700000000000, 2, 'a'),
      Hlc(5, 0, 'z'),
    ];
    final byClock = [...stamps]..sort();
    final byString = [...stamps]..sort((x, y) => x.toString().compareTo(y.toString()));
    expect(byString, byClock);
  });

  test('node ids may contain dashes', () {
    final h = Hlc(42, 1, 'my-laptop-1');
    expect(Hlc.parse(h.toString()).nodeId, 'my-laptop-1');
  });

  test('send follows wall time, and never goes backwards', () {
    var h = const Hlc.zero('a');
    h = h.send(at(1000));
    expect((h.millis, h.counter), (1000, 0));
    h = h.send(at(1000));
    expect((h.millis, h.counter), (1000, 1));
    // Wall clock jumps back: keep the higher time, bump the counter.
    h = h.send(at(500));
    expect((h.millis, h.counter), (1000, 2));
  });

  test('receive moves past a remote clock that is ahead', () {
    final local = Hlc(1000, 0, 'a');
    final remote = Hlc(2000, 7, 'b');
    final after = local.receive(remote, at(1500));
    expect(after > remote, isTrue);
    expect(after.nodeId, 'a');
    expect((after.millis, after.counter), (2000, 8));
  });

  test('receive uses wall time when it is ahead of both', () {
    final after = Hlc(1000, 3, 'a').receive(Hlc(1200, 9, 'b'), at(5000));
    expect((after.millis, after.counter), (5000, 0));
  });

  test('receive rejects remote clocks far in the future', () {
    final future = Hlc(at(0).add(const Duration(hours: 2)).millisecondsSinceEpoch, 0, 'b');
    expect(() => const Hlc.zero('a').receive(future, at(0)), throwsA(isA<ClockDriftException>()));
  });

  test('a change made after seeing another always sorts after it', () {
    final rng = Random(7);
    final clocks = [
      for (final id in ['a', 'b', 'c'])
        // Each device's wall clock is skewed by up to ±30 s.
        (id: id, skew: rng.nextInt(60000) - 30000),
    ];
    var wall = 1700000000000;
    final hlcs = {for (final c in clocks) c.id: Hlc.zero(c.id)};
    Hlc? lastSeen;
    for (var i = 0; i < 5000; i++) {
      wall += rng.nextInt(50);
      final device = clocks[rng.nextInt(clocks.length)];
      final now = at(wall + device.skew);
      var h = hlcs[device.id]!;
      if (lastSeen != null) h = h.receive(lastSeen, now);
      h = h.send(now);
      if (lastSeen != null) expect(h > lastSeen, isTrue);
      hlcs[device.id] = h;
      lastSeen = h;
    }
  });

  test('SyncClock ticks monotonically', () {
    var t = 1000;
    final clock = SyncClock('dev', now: () => at(t));
    final first = clock.tick();
    final second = clock.tick();
    t = 900;
    final third = clock.tick();
    expect(first < second && second < third, isTrue);
  });
}
