import 'dart:math' as math;

import 'package:looper_repository/looper_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/theme/looper_theme.dart';

/// How many inputs the Levels view has room for.
const int kReadoutInputMeters = 5;

/// How many outputs the Levels view has room for.
const int kReadoutOutputMeters = 2;

/// How long a meter's peak mark holds before it falls to the level.
const Duration kReadoutPeakHold = Duration(seconds: 1);

/// How long a clip stays marked on the Levels view.
const Duration kReadoutClipHold = Duration(seconds: 5);

/// The Levels view's meters from the engine's levels (SEG-237): each input
/// and each output pair, how full it is on the stage's scale, its held peak,
/// and its clip, marked for [kReadoutClipHold] after it happens.
///
/// Holds each meter's peak and last clip between reads, so it lives as long
/// as the readout it feeds.
class ReadoutLevelsMeter {
  /// Creates a [ReadoutLevelsMeter] that reads the time from [now].
  new({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final _peaks = <String, ({int fill, DateTime at})>{};
  final _clips = <String, DateTime>{};

  /// The meters for [levels], named from [inputNames] and [outputNames] by
  /// input channel and output pair; a meter with no name is pushed with an
  /// empty one, which the readout words.
  ReadoutLevels read(
    MeterLevels levels, {
    Map<int, String> inputNames = const {},
    Map<int, String> outputNames = const {},
  }) {
    final now = _now();
    ReadoutMeter meter(String key, String name, double peak) {
      final fill = (peakMeterFill(peak) * 100).round();
      final held = _peaks[key];
      if (held == null ||
          fill >= held.fill ||
          now.difference(held.at) > kReadoutPeakHold) {
        _peaks[key] = (fill: fill, at: now);
      }
      if (peak >= kClipPeak) _clips[key] = now;
      final clip = _clips[key];
      return ReadoutMeter(
        name: name,
        fill: fill,
        peak: _peaks[key]!.fill,
        clip: clip != null && now.difference(clip) < kReadoutClipHold,
      );
    }

    final inputs = [
      for (
        var input = 0;
        input < math.min(levels.inputPeaks.length, kReadoutInputMeters);
        input++
      )
        meter('in:$input', inputNames[input] ?? '', levels.inputPeak(input)),
    ];
    final pairs = (levels.outputPeaks.length + 1) ~/ 2;
    final outputs = [
      for (var bus = 0; bus < math.min(pairs, kReadoutOutputMeters); bus++)
        meter(
          'out:$bus',
          outputNames[bus] ?? '',
          math.max(
            levels.outputChannelPeak(2 * bus),
            levels.outputChannelPeak(2 * bus + 1),
          ),
        ),
    ];
    String? clipped;
    DateTime? latest;
    for (final MapEntry(:key, value: at) in _clips.entries) {
      final shown = switch (key.split(':')) {
        ['in', final index] => int.parse(index) < inputs.length,
        ['out', final index] => int.parse(index) < outputs.length,
        _ => false,
      };
      if (!shown || now.difference(at) >= kReadoutClipHold) continue;
      if (latest == null || at.isAfter(latest)) {
        latest = at;
        clipped = key;
      }
    }
    return ReadoutLevels(
      inputs: inputs,
      outputs: outputs,
      outputChannels: levels.outputPeaks.length,
      clipped: clipped,
      clippedAgo: latest == null ? 0 : now.difference(latest).inSeconds,
    );
  }
}
