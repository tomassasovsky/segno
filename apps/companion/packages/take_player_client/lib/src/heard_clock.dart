import 'dart:collection';
import 'dart:math';

/// Reads the engine's clock between its steps.
///
/// The engine moves its clock once for each block it mixes, and a device can
/// ask for some blocks at a time. A watch fills in: right after a step the
/// engine is the furthest ahead of it, so the furthest of a short while is the
/// difference between the two.
class HeardClock {
  /// Creates a [HeardClock] for an engine that is at [_start].
  new(this._start);

  /// Long enough for several steps, and short enough to forget a time in which
  /// the engine stood still.
  static const _while = Duration(milliseconds: 250);

  final Duration _start;
  final Queue<({Duration watch, Duration ahead})> _reads = Queue();

  /// The time now, from the engine's own time and that of a watch.
  Duration read({required Duration engine, required Duration watch}) {
    // The device takes a moment to start, which is not to be counted.
    if (_reads.isEmpty && engine == _start) return engine;
    _reads.add((watch: watch, ahead: engine - watch));
    while (watch - _reads.first.watch > _while) {
      _reads.removeFirst();
    }
    return watch +
        Duration(
          microseconds: _reads
              .map((read) => read.ahead.inMicroseconds)
              .reduce(max),
        );
  }
}
