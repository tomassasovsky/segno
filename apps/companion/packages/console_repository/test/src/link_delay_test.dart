import 'package:console_repository/src/link_delay.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group(LinkDelayMeter, () {
    late LinkDelayMeter meter;

    setUp(() => meter = LinkDelayMeter());

    /// Asks at [at] ms and hears the answer [delay] ms later.
    void exchange(int at, int delay) => meter
      ..asked(at * 1000)
      ..answered(at * 1000, at: (at + delay) * 1000, delay: delay * 1000);

    test('has no delay before the first answer', () {
      expect(meter.delayAt(0), isNull);
      meter.asked(0);
      expect(meter.delayAt(1000), isNull);
    });

    test('has the median and the longest', () {
      for (final (index, delay) in [8, 26, 7, 9, 8].indexed) {
        exchange(index * 1000, delay);
      }
      expect(meter.delayAt(5000000), (usual: 8000, slowest: 26000));
    });

    test('forgets an exchange after half a minute', () {
      exchange(0, 100);
      exchange(1000, 10);
      expect(meter.delayAt(30100000)?.slowest, 100000);
      expect(meter.delayAt(30100001)?.slowest, 10000);
      expect(meter.delayAt(31010001), isNull);
    });

    test('counts the oldest open question once it is the slowest', () {
      exchange(0, 10);
      meter
        ..asked(1000000)
        ..asked(2000000);
      expect(meter.delayAt(1005000)?.slowest, 10000);
      expect(meter.delayAt(2500000), (usual: 10000, slowest: 1500000));
    });

    test('takes the answer to a later question for the older ones too', () {
      meter
        ..asked(0)
        ..asked(1000000)
        ..answered(1000000, at: 1010000, delay: 10000);
      expect(meter.delayAt(5000000), (usual: 10000, slowest: 10000));
    });

    test('drops an answer to nothing it asked, and an impossible one', () {
      meter
        ..answered(0, at: 10000, delay: 10000)
        ..asked(20000)
        ..answered(20000, at: 30000, delay: -1);
      expect(meter.delayAt(30000), isNull);
    });
  });
}
