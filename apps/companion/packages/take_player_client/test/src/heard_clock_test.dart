import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/src/heard_clock.dart';

const _frame = Duration(milliseconds: 16);
const _start = Duration(seconds: 3);

void main() {
  group(HeardClock, () {
    late HeardClock clock;

    setUp(() => clock = HeardClock(_start));

    /// The reads of [frames] screen frames from [first] on, of an engine that
    /// moves its clock by [step] at a time.
    List<Duration> read(
      int frames, {
      int first = 0,
      Duration step = const Duration(milliseconds: 43),
      Duration behind = Duration.zero,
    }) => [
      for (var frame = first; frame < first + frames; frame++)
        if (_frame * frame - behind case final run)
          clock.read(
            engine: _start + step * (run.inMicroseconds ~/ step.inMicroseconds),
            watch: _frame * frame,
          ),
    ];

    test('waits for a device that has not started', () {
      expect(clock.read(engine: _start, watch: _frame), _start);
      expect(clock.read(engine: _start, watch: _frame * 20), _start);
    });

    test('moves with each frame although the engine moves in steps', () {
      final reads = read(200).skip(20).toList();

      for (var i = 1; i < reads.length; i++) {
        expect(
          reads[i] - reads[i - 1],
          _between(
            const Duration(milliseconds: 5),
            const Duration(milliseconds: 27),
          ),
        );
      }
      expect(
        reads.last,
        _between(
          _start + _frame * 199 - const Duration(milliseconds: 16),
          _start + _frame * 199,
        ),
      );
    });

    test('follows an engine that stood still for a while', () {
      read(100);
      const pause = Duration(seconds: 2);
      final reads = read(50, first: 300, behind: pause);

      expect(
        reads.last,
        _between(
          _start + _frame * 349 - pause - const Duration(milliseconds: 16),
          _start + _frame * 349 - pause,
        ),
      );
    });
  });
}

Matcher _between(Duration low, Duration high) =>
    allOf(greaterThanOrEqualTo(low), lessThanOrEqualTo(high));
