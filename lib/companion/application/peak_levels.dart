import 'dart:math' as math;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/sound_rig.dart';

/// Keeps the highest levels between two reads, so a hit that falls between
/// them still shows.
class PeakLevels {
  final _tracks = _Peaks();
  final _inputs = _Peaks();
  final _instruments = _Peaks();

  /// Takes in what the meters read now.
  void hear(MeterLevels levels) {
    _tracks.hear([for (final track in levels.tracks) track.peak]);
    _inputs.hear(levels.inputPeaks);
  }

  /// Takes in the level of each instrument's slot.
  void hearInstruments(List<double> peaks) => _instruments.hear(peaks);

  /// The highest levels since the last call, for the tracks and inputs of
  /// [rig]. A stereo pair shows its louder side.
  LiveLevels take(SoundRig rig) {
    final levels = LiveLevels(
      tracks: [for (final channel in rig.channels) _tracks.at(channel)],
      inputs: {
        for (final (:input, :paired) in rig.inputs)
          input: paired
              ? math.max(_inputs.at(input), _inputs.at(input + 1))
              : _inputs.at(input),
        for (final (:input, paired: _) in rig.instruments)
          input: _instruments.at(input - kInstrumentSourceBase),
      },
    );
    _tracks.restart();
    _inputs.restart();
    _instruments.restart();
    return levels;
  }
}

class _Peaks {
  List<double> _now = const [];
  List<double> _highest = const [];

  void hear(List<double> peaks) {
    _now = peaks;
    _highest = [
      for (final (index, peak) in peaks.indexed)
        math.max(peak, _highest.elementAtOrNull(index) ?? 0),
    ];
  }

  int at(int index) =>
      ((_highest.elementAtOrNull(index) ?? 0).clamp(0.0, 1.0) * 255).round();

  // A level that stays the same is not announced again, so it is where the
  // next read starts.
  void restart() => _highest = _now;
}
