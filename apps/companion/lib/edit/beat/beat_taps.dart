/// The taps of a player who taps along with a loop.
class BeatTaps {
  /// A tap this long after the last one, in µs, starts a new count.
  static const int _apart = 2 * Duration.microsecondsPerSecond;
  static const int _fewest = 4;
  static const int _most = 8;

  final List<int> _taps = [];

  /// Counts a tap at [now], in µs, and says how long a beat is, or null as long
  /// as there are too few.
  Duration? tapAt(int now) {
    if (_taps.isNotEmpty && now - _taps.last > _apart) _taps.clear();
    _taps.add(now);
    if (_taps.length > _most) _taps.removeAt(0);
    final beat = _taps.length < _fewest
        ? 0
        : (_taps.last - _taps.first) ~/ (_taps.length - 1);
    return beat > 0 ? Duration(microseconds: beat) : null;
  }
}
