import 'dart:convert';
import 'dart:io';

/// The stems of one looper track of a take: what the console rendered of it.
class TakeStems {
  /// Creates a [TakeStems].
  const new({required this.channel, required this.lanes, this.heard});

  /// The looper track, from 0.
  final int channel;

  /// Its lanes, each as it was heard and without its effects.
  final List<LaneStems> lanes;

  /// The track as it was heard, when it had effects of its own: its lanes
  /// together, at their places, through those effects. Null when it had none,
  /// and then [lanes] together are what was heard.
  final String? heard;
}

/// The stems of one lane of a looper track.
class LaneStems {
  /// Creates a [LaneStems].
  const new({required this.lane, required this.wet, this.dry});

  /// The lane, from 0.
  final int lane;

  /// The lane through its own effects.
  final String wet;

  /// The lane without them, or null when that is not there.
  final String? dry;
}

/// Reads which stems a take has.
abstract final class TakeStemsReader {
  static final _wet = RegExp(r'^stems/wet/track\d+-lane\d+\.wav$');
  static final _dry = RegExp(r'^stems/dry/track\d+-lane\d+\.wav$');
  static final _heard = RegExp(r'^stems/heard/track\d+\.wav$');

  /// The stems that `stems/stems.json` in [captureDir] names, by looper track,
  /// and none when it does not read. A name can come from another device, so
  /// only those of a stem are taken. Whether a file is there is not looked at.
  static List<TakeStems> read(String captureDir) {
    final Object? json;
    try {
      json = jsonDecode(
        File('$captureDir/stems/stems.json').readAsStringSync(),
      );
    } on FileSystemException {
      return const [];
    } on FormatException {
      return const [];
    }
    final lanes = <int, List<LaneStems>>{};
    for (final entry in _entriesOf(json, 'lanes')) {
      if (entry
          case {
            'channel': final int channel,
            'lane': final int lane,
            'wet': final String wet,
          }
          when _wet.hasMatch(wet)) {
        final dry = entry['dry'];
        lanes
            .putIfAbsent(channel, () => [])
            .add(
              LaneStems(
                lane: lane,
                wet: wet,
                dry: dry is String && _dry.hasMatch(dry) ? dry : null,
              ),
            );
      }
    }
    final heard = {
      for (final entry in _entriesOf(json, 'tracks'))
        if (entry
            case {'channel': final int channel, 'heard': final String file}
            when _heard.hasMatch(file))
          channel: file,
    };
    return [
      for (final MapEntry(key: channel, value: lanes) in lanes.entries)
        TakeStems(channel: channel, lanes: lanes, heard: heard[channel]),
    ];
  }

  static Iterable<Map<String, Object?>> _entriesOf(Object? json, String key) =>
      switch (json) {
        final Map<String, Object?> index => switch (index[key]) {
          final List<Object?> entries =>
            entries.whereType<Map<String, Object?>>(),
          _ => const [],
        },
        _ => const [],
      };
}
