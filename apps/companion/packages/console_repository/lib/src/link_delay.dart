/// How long a message to the console and back takes, in µs, over the last half
/// minute: the usual time (the median) and the longest.
typedef LinkDelay = ({int usual, int slowest});

/// Measures the [LinkDelay] from the questions about the console's time. All
/// times are µs of this device's clock.
class LinkDelayMeter {
  /// How long an exchange counts.
  static const int windowMicros = 30 * Duration.microsecondsPerSecond;

  /// The questions without an answer, by when they were asked, in order.
  final List<int> _open = [];

  /// The exchanges, by when the answer was heard, in order.
  final List<({int at, int delay})> _done = [];

  /// The console was asked [at].
  void asked(int at) => _open.add(at);

  /// The answer to the question of [asked] was heard [at]. It took [delay],
  /// without the time the console needed.
  void answered(int asked, {required int at, required int delay}) {
    // From before this meter, or of a clock that went back.
    if (!_open.contains(asked) || delay < 0) return;
    // The console answers in order.
    _open.removeWhere((other) => other <= asked);
    _done
      ..removeWhere((exchange) => _isOver(exchange.at, at))
      ..add((at: at, delay: delay));
  }

  static bool _isOver(int at, int now) => now - at > windowMicros;

  /// The delay as it is [now], or null without an answer in the last half
  /// minute. A question that waits for its answer longer than any other did is
  /// the slowest already.
  LinkDelay? delayAt(int now) {
    final delays = [
      for (final (:at, :delay) in _done)
        if (!_isOver(at, now)) delay,
    ]..sort();
    if (delays.isEmpty) return null;
    final waiting = _open.isEmpty ? 0 : now - _open.first;
    return (
      usual: delays[delays.length ~/ 2],
      slowest: waiting > delays.last ? waiting : delays.last,
    );
  }
}
