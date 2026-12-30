import 'dart:math' as math;

import 'package:instrument_repository/src/models/sound.dart';

/// A part of the path a sound takes through effects.
sealed class EffectStage {
  const new();
}

/// One effect.
final class SingleEffect extends EffectStage {
  /// [effect] alone.
  const new(this.effect);

  /// The effect.
  final AbletonEffect effect;
}

/// Paths side by side: each takes the sound, and they add up.
final class SideBySide extends EffectStage {
  /// The [paths] side by side.
  const new(this.paths);

  /// The paths; one of no stages is the sound as it came.
  final List<List<EffectStage>> paths;
}

/// Where a chain or a return plays to: a return, or null for the rack's own
/// sound, and its gain to each return.
typedef EffectRoute = ({int? output, List<double> sends});

/// The effects of [path] up to its first paths side by side, those, and what
/// comes after them.
({List<AbletonEffect> effects, SideBySide? split, List<EffectStage> after})
firstSplitOf(List<EffectStage> path) {
  final at = path.indexWhere((stage) => stage is SideBySide);
  final lead = at < 0 ? path : path.sublist(0, at);
  return (
    effects: List.unmodifiable([
      for (final stage in lead)
        if (stage case SingleEffect(:final effect)) effect,
    ]),
    split: at < 0 ? null : path[at] as SideBySide,
    after: at < 0 ? const [] : path.sublist(at + 1),
  );
}

/// Lays effect paths out as a rack's returns, which play one into another.
final class EffectRouter {
  /// A router for the rack's own returns, each a path and where it plays to,
  /// which keep their places.
  new([List<(List<EffectStage>, EffectRoute)> own = const []])
    : _returns = List.filled(own.length, null, growable: true) {
    for (final (i, (path, to)) in own.indexed) {
      _returns[i] = _returnOf(path, to);
    }
  }

  final List<AbletonReturn?> _returns;

  /// The rack's returns: its own, then the ones the paths take.
  List<AbletonReturn> get returns => List.unmodifiable(_returns.nonNulls);

  /// Where a sound plays to for it to go through each of [paths] and on [to].
  EffectRoute into(List<List<EffectStage>> paths, EffectRoute to) {
    // The sound as it came needs no return of its own.
    final plain = paths.indexWhere((path) => path.isEmpty);
    final taken = [
      for (final (i, path) in paths.indexed)
        if (i != plain) _add(path, to),
    ];
    final (:output, :sends) = plain < 0
        ? (output: taken.removeAt(0), sends: const <double>[])
        : to;
    final count = math.max(sends.length, (taken.lastOrNull ?? -1) + 1);
    double gain(int to) =>
        taken.contains(to) ? 1 : sends.elementAtOrNull(to) ?? 0;
    return (
      output: output,
      sends: List.unmodifiable(List.generate(count, gain)),
    );
  }

  int _add(List<EffectStage> path, EffectRoute to) {
    final at = _returns.length;
    _returns.add(null);
    _returns[at] = _returnOf(path, to);
    return at;
  }

  AbletonReturn _returnOf(List<EffectStage> path, EffectRoute to) {
    final (:effects, :split, :after) = firstSplitOf(path);
    final (:output, :sends) = split == null
        ? to
        : into(
            split.paths,
            after.isEmpty ? to : (output: _add(after, to), sends: const []),
          );
    return AbletonReturn(effects: effects, output: output, sends: sends);
  }
}
