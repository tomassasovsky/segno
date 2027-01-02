import 'dart:collection';

import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:take_player_client/src/take_player.dart';
import 'package:take_player_client/src/voice_plan.dart';

/// A straight line from the level before it to `gain`, on the engine's clock.
typedef LevelLine = ({Duration from, Duration to, double gain});

/// The lines of [plan] that change its level, when it is played from the moment
/// [at] of the engine's clock.
List<LevelLine> linesOf(VoicePlan plan, {required Duration at}) => [
  for (var i = 1; i < plan.levels.length; i++)
    if (plan.levels[i].gain != plan.levels[i - 1].gain)
      (
        from: at + plan.levels[i - 1].at,
        to: at + plan.levels[i].at,
        gain: plan.levels[i].gain,
      ),
];

/// The level of [plan] at [moment] of it.
double gainAt(VoicePlan plan, Duration moment) {
  var before = plan.levels.first;
  for (final level in plan.levels) {
    if (level.at > moment) {
      final part = (moment - before.at).inMicroseconds;
      if (part <= 0) return before.gain;
      final whole = (level.at - before.at).inMicroseconds;
      return before.gain + (level.gain - before.gain) * part / whole;
    }
    before = level;
  }
  return before.gain;
}

/// A voice that the engine plays or will play.
class ScheduledVoice {
  /// Creates a [ScheduledVoice].
  new({
    required this.source,
    required this.handle,
    required this.at,
    required this.end,
    required Iterable<LevelLine> lines,
  }) : _lines = Queue.of(lines);

  /// An engine that is asked for a shorter fade than this does none.
  static const _shortest = Duration(milliseconds: 5);

  /// The file it plays.
  final PlayerSource source;

  /// What the engine knows it by.
  final SoundHandle handle;

  /// When its plan starts, on the engine's clock.
  final Duration at;

  /// When it ends, on the engine's clock.
  Duration end;

  final Queue<LevelLine> _lines;
  Duration _busyUntil = Duration.zero;

  /// Gives [engine] the next line, once the one before it is over at [now]: a
  /// voice has one fade at a time.
  ///
  /// A line is known to the engine before it starts, and is exact, unless it
  /// follows another one at once. It then starts as late as this is called, and
  /// ends in time.
  void follow(SoLoud engine, Duration now) {
    while (_lines.isNotEmpty && _busyUntil <= now) {
      final line = _lines.removeFirst();
      if (line.to <= now && line.from < now) {
        engine.setVolume(handle, line.gain);
        continue;
      }
      final from = line.from > now ? line.from : now;
      final time = line.to - from;
      _busyUntil = from + (time > _shortest ? time : _shortest);
      engine.fadeScheduled(handle, from, line.gain, _busyUntil - from);
    }
  }
}
