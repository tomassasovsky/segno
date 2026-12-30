/// Finds how far the console's clock is ahead of this device's, from the
/// times of short exchanges. All times are µs of a monotonic clock.
class ClockSync {
  /// How many exchanges it looks back.
  static const int window = 8;

  /// A change from this size on is taken at once.
  static const int stepMicros = 5000;

  final List<({int offset, int delay})> _samples = [];
  int? _offset;

  /// Adds one exchange: sent here at [t1], received there at [t2], answered
  /// there at [t3], received here at [t4].
  void add({
    required int t1,
    required int t2,
    required int t3,
    required int t4,
  }) {
    final sample = (
      offset: ((t2 - t1) + (t3 - t4)) ~/ 2,
      delay: (t4 - t1) - (t3 - t2),
    );
    // Stamps of two different exchanges, or of a clock that went back.
    if (sample.delay < 0) return;
    // The true offset is within half the delay of each sample. Two samples
    // that leave no common one were taken by different clocks: the device
    // slept, or the console started again.
    if (_samples.any((other) => _contradicts(sample, other))) _samples.clear();
    if (_samples.length == window) _samples.removeAt(0);
    _samples.add(sample);

    final best = _best!.offset;
    final current = _offset;
    // While the window fills, nothing on the screen follows the clock yet.
    _offset =
        current == null ||
            _samples.length < window ||
            (best - current).abs() >= stepMicros
        ? best
        : current + ((best - current) / 4).round();
  }

  static bool _contradicts(
    ({int offset, int delay}) a,
    ({int offset, int delay}) b,
  ) => 2 * (a.offset - b.offset).abs() > a.delay + b.delay + 2;

  /// Wi-Fi only ever makes an exchange slower, on one of its ways, so the
  /// fastest one tells the most.
  ({int offset, int delay})? get _best => _samples.isEmpty
      ? null
      : _samples.reduce((a, b) => b.delay < a.delay ? b : a);

  /// What to add to this device's time for the console's, or null before the
  /// first exchange. A small change slides in, so a playhead does not jump.
  int? get offsetMicros => _offset;

  /// The delay of the exchange [offsetMicros] comes from.
  int? get delayMicros => _best?.delay;
}
