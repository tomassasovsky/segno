import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

/// Adds an exchange with a console whose clock is [offset] ahead: [there] µs
/// on the way out, [back] µs on the way in. Returns its delay.
int _exchange(
  ClockSync sync, {
  required int offset,
  required int there,
  required int back,
  int at = 1000000,
}) {
  sync.add(
    t1: at,
    t2: at + there + offset,
    t3: at + there + offset + 40,
    t4: at + there + 40 + back,
  );
  return there + back;
}

/// The shortest of the [delays] that a [ClockSync] still looks back on.
int _best(List<int> delays) =>
    delays.skip(max(0, delays.length - ClockSync.window)).reduce(min);

void main() {
  group(ClockSync, () {
    late ClockSync sync;

    setUp(() => sync = ClockSync());

    test('knows nothing before the first exchange', () {
      expect(sync.offsetMicros, isNull);
    });

    test('finds the offset of an even exchange', () {
      _exchange(sync, offset: -70000000, there: 800, back: 800);
      expect(sync.offsetMicros, -70000000);
    });

    test('is right within half the delay when one way is slow', () {
      const offset = 123456789;
      for (var seed = 0; seed < 200; seed++) {
        final random = Random(seed);
        final sync = ClockSync();
        final delays = <int>[];
        for (var i = 0; i < 8 + random.nextInt(40); i++) {
          // Wi-Fi's own time, and now and then a spike on one way.
          final spike = random.nextInt(3) == 0 ? random.nextInt(80000) : 0;
          final out = random.nextBool();
          delays.add(
            _exchange(
              sync,
              offset: offset,
              there: 500 + random.nextInt(500) + (out ? spike : 0),
              back: 500 + random.nextInt(500) + (out ? 0 : spike),
              at: 1000000 * i,
            ),
          );
        }
        // Sliding between two best exchanges keeps to the wider bound of the
        // two, and none here can be over 1 ms.
        expect(
          (sync.offsetMicros! - offset).abs(),
          lessThanOrEqualTo(max(_best(delays) / 2, 1000)),
          reason: 'seed $seed',
        );
      }
    });

    test('is within half the delay after the first burst', () {
      const offset = 123456789;
      for (var seed = 0; seed < 200; seed++) {
        final random = Random(seed);
        final sync = ClockSync();
        final delays = <int>[];
        for (var i = 0; i < ClockSync.window - 1; i++) {
          delays.add(
            _exchange(
              sync,
              offset: offset,
              there: 500 + random.nextInt(60000),
              back: 500 + random.nextInt(500),
              at: 50000 * i,
            ),
          );
          expect(
            (sync.offsetMicros! - offset).abs(),
            lessThanOrEqualTo(_best(delays) / 2 + 1),
            reason: 'seed $seed',
          );
        }
      }
    });

    test('slides over a small change', () {
      for (var i = 0; i < ClockSync.window; i++) {
        _exchange(sync, offset: 1000, there: 6000, back: 6000);
      }
      _exchange(sync, offset: 5000, there: 3000, back: 3000);
      expect(sync.offsetMicros, 2000);
      for (var i = 0; i < 40; i++) {
        _exchange(sync, offset: 5000, there: 3000, back: 3000);
      }
      expect(sync.offsetMicros, closeTo(5000, 2));
    });

    test('steps over a large change', () {
      for (var i = 0; i < ClockSync.window; i++) {
        _exchange(sync, offset: 1000, there: 9000, back: 9000);
      }
      _exchange(sync, offset: 7000, there: 3000, back: 3000);
      expect(sync.offsetMicros, 7000);
    });

    test('forgets the old exchanges when a clock jumped', () {
      for (var i = 0; i < ClockSync.window; i++) {
        _exchange(sync, offset: 1000, there: 500, back: 500);
      }
      // A device that slept, and an exchange slower than all before it.
      _exchange(sync, offset: 9000000, there: 2000, back: 2000);
      expect(sync.offsetMicros, 9000000);
    });

    test('looks back ${ClockSync.window} exchanges', () {
      _exchange(sync, offset: 0, there: 10, back: 10);
      // Slower and uneven: these are 100 µs off.
      for (var i = 0; i < ClockSync.window - 1; i++) {
        _exchange(sync, offset: 0, there: 500, back: 300);
      }
      expect(sync.offsetMicros, 0);
      // The first one is out of sight, and the offset slides off.
      _exchange(sync, offset: 0, there: 500, back: 300);
      expect(sync.offsetMicros, 25);
    });

    test('ignores an exchange that ends before it began', () {
      sync.add(t1: 5000, t2: 0, t3: 0, t4: 4000);
      expect(sync.offsetMicros, isNull);
    });
  });
}
