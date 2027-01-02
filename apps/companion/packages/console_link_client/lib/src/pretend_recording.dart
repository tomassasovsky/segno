import 'package:companion_protocol/companion_protocol.dart';

/// How loops record on the try-out console. All its tracks are as long as the
/// others, so none has a loop length of its own.
class PretendRecording {
  /// Whether the press that ends a first loop goes on to overdub.
  bool overdubs = false;

  final Map<int, RecordTiming> _ownTimings = {};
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
    ownBars: const {},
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

  /// Sets the length of a first loop. Returns whether it can be.
  bool setBars(int? bars) {
    if (bars == null || bars < 0 || bars > 64) return false;
    _bars = bars;
    return true;
  }

  /// Sets how much older layers fade, on the track at [channel] or on those
  /// without a setting of their own. Returns whether it can be.
  bool setFade(int? channel, int? percent) {
    if (percent == null ? channel == null : percent < 0 || percent > 100) {
      return false;
    }
    if (channel == null) {
      _fade = percent!;
    } else {
      _setOwn(_ownFades, channel, percent);
    }
    return true;
  }

  static void _setOwn<T>(Map<int, T> own, int channel, T? value) =>
      value == null ? own.remove(channel) : own[channel] = value;
}
