import 'package:companion_protocol/companion_protocol.dart';

/// How loops record on the try-out console.
class PretendRecording {
  /// Whether the press that ends a first loop goes on to overdub.
  bool overdubs = false;

  final Map<int, RecordTiming> _ownTimings = {};
  final Map<int, int> _ownBars = {};
  final Map<int, int> _ownFades = {};
  int _countIn = 0;
  bool _onSound = false;
  int _bars = 0;
  int _fade = 0;

  /// What the app is told, while the console has [click].
  RecordingInfo infoWith(ClickMode click) => RecordingInfo(
    ownTimings: {..._ownTimings},
    countIn: _countIn,
    onSound: _onSound,
    overdubs: overdubs,
    bars: _bars,
    ownBars: {..._ownBars},
    end: FirstLoopEnd.of(follows: true, timed: true, click: click),
    fade: _fade,
    ownFades: {..._ownFades},
  );

  /// Sets when a take starts on the track at [channel].
  void setTiming(int channel, RecordTiming? timing) =>
      _setOwn(_ownTimings, channel, timing);

  /// Sets what comes before a recording. Returns whether it can be.
  bool setStart({required int countIn, required bool onSound}) {
    if (!const {0, 1, 2, 4}.contains(countIn) || (onSound && countIn > 0)) {
      return false;
    }
    _countIn = countIn;
    _onSound = onSound;
    return true;
  }

  /// Sets the length of a first loop, on the track at [channel] or on those
  /// without one of their own. Returns whether it can be.
  bool setBars(int? channel, int? bars) => _set(
    channel,
    bars,
    most: 64,
    own: _ownBars,
    setDefault: (bars) => _bars = bars,
  );

  /// Sets how much older layers fade, on the track at [channel] or on those
  /// without a setting of their own. Returns whether it can be.
  bool setFade(int? channel, int? percent) => _set(
    channel,
    percent,
    most: 100,
    own: _ownFades,
    setDefault: (percent) => _fade = percent,
  );

  static bool _set(
    int? channel,
    int? value, {
    required int most,
    required Map<int, int> own,
    required void Function(int value) setDefault,
  }) {
    if (value == null ? channel == null : value < 0 || value > most) {
      return false;
    }
    if (channel == null) {
      setDefault(value!);
    } else {
      _setOwn(own, channel, value);
    }
    return true;
  }

  static void _setOwn<T>(Map<int, T> own, int channel, T? value) =>
      value == null ? own.remove(channel) : own[channel] = value;
}
