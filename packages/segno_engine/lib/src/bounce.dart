import 'package:meta/meta.dart';
import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/backing.dart';
import 'package:segno_engine/src/fx_recipe.dart';
import 'package:segno_engine/src/mix_settings.dart';

/// One Bounce (#1202, `le_bounce_request`): a finished memory render put on
/// one track in a single callback drain.
@immutable
class BounceRequest {
  /// Creates a [BounceRequest].
  const new({
    required this.job,
    required this.destination,
    required this.keepSources,
    this.topology,
    this.laneFx = const [],
    this.trackFx,
  });

  /// The finished memory render ([EngineSelectedRender.beginRender]).
  final int job;

  /// The track that receives the result.
  final int destination;

  /// Whether the sources stay as they are. When false, every source other
  /// than [destination] is cleared in the same drain.
  final bool keepSources;

  /// The destination's lane count, routing and mix, applied first; `null`
  /// keeps them. Its revision only has to be valid: no mix receipt follows.
  final EngineMixSettings? topology;

  /// The destination's lane chains, from lane 0; the rest are emptied.
  final List<FxRecipe> laneFx;

  /// The destination's track chain, or `null` for an empty one.
  final FxRecipe? trackFx;
}

/// An audio file put on one empty track as its take (SEG-225,
/// `le_bounce_request` with a buffer).
@immutable
class ImportRequest {
  /// Creates an [ImportRequest].
  const new({
    required this.audio,
    required this.destination,
    this.lengthFrames = 0,
    this.bars = 0,
    this.topology,
    this.laneFx = const [],
    this.trackFx,
  });

  /// The decoded file, at the engine's rate. The engine copies it, so the
  /// caller still owns it afterwards.
  final DecodedAudio audio;

  /// The empty track that receives it.
  final int destination;

  /// The take's length: silence follows a shorter file. 0 is the file's own.
  final int lengthFrames;

  /// Above 0, the take is this many bars, which sets the tempo; only where no
  /// other track holds or needs the loop. 0 leaves the tempo to the rule a
  /// first recording follows.
  final int bars;

  /// The destination's lane count, routing and mix, applied first; `null`
  /// keeps them.
  final EngineMixSettings? topology;

  /// The destination's lane chains, from lane 0; the rest are emptied.
  final List<FxRecipe> laneFx;

  /// The destination's track chain, or `null` for an empty one.
  final FxRecipe? trackFx;
}

/// The Undo or Redo of a whole Bounce (`le_bounce_recover_request`).
@immutable
class BounceRecovery {
  /// Creates a [BounceRecovery].
  const new({
    required this.destination,
    required this.redo,
    this.topology,
    this.laneFx = const [],
    this.trackFx,
  });

  /// The Bounce's destination ([BounceGroup.destination]).
  final int destination;

  /// Whether to redo the Bounce rather than undo it.
  final bool redo;

  /// The lane count, routing and mix of the side coming back.
  final EngineMixSettings? topology;

  /// The lane chains of the side coming back, from lane 0.
  final List<FxRecipe> laneFx;

  /// The track chain of the side coming back, or `null` for an empty one.
  final FxRecipe? trackFx;
}

/// The Bounce that owns a track's next Undo or Redo step
/// (`le_bounce_group`).
@immutable
class BounceGroup {
  /// Creates a [BounceGroup].
  const new({
    required this.destination,
    required this.sources,
    required this.whole,
  });

  /// The track that received the result.
  final int destination;

  /// The tracks the Bounce cleared; empty when it kept its sources.
  final Set<int> sources;

  /// Whether the Bounce is the next step on every one of its tracks. False
  /// when a newer edit on one of them has to be undone first.
  final bool whole;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BounceGroup &&
          destination == other.destination &&
          sources.length == other.sources.length &&
          sources.containsAll(other.sources) &&
          whole == other.whole;

  @override
  int get hashCode =>
      Object.hash(destination, Object.hashAllUnordered(sources), whole);

  @override
  String toString() =>
      'BounceGroup(destination: $destination, sources: $sources, '
      'whole: $whole)';
}
