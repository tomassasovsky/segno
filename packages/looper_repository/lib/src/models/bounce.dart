import 'package:audio_values/audio_values.dart';
import 'package:looper_repository/src/models/selected_render.dart';
import 'package:meta/meta.dart';

/// How a Bounce ended.
@immutable
class BounceOutcome {
  /// Creates a [BounceOutcome].
  const new({required this.result, this.cancelled = false});

  /// [EngineResult.ok] once the result is on its track; otherwise why nothing
  /// changed.
  final EngineResult result;

  /// Whether it was cancelled before the result went in: nothing changed.
  final bool cancelled;

  /// Whether the result is on its track.
  bool get landed => result.isOk && !cancelled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BounceOutcome &&
          result == other.result &&
          cancelled == other.cancelled;

  @override
  int get hashCode => Object.hash(result, cancelled);

  @override
  String toString() => 'BounceOutcome(result: $result, cancelled: $cancelled)';
}

/// A running Bounce: the render, then the result going onto its track.
@immutable
class BounceRun {
  /// Creates a [BounceRun].
  const new({
    required this.progress,
    required this.outcome,
    required this._cancel,
  });

  /// The render's progress.
  final Stream<RenderProgress> progress;

  /// How it ended.
  final Future<BounceOutcome> outcome;

  final void Function() _cancel;

  /// Cancels it and changes nothing, unless the result was already sent to
  /// the audio callback: then it lands, and [outcome] says so.
  void cancel() => _cancel();
}

/// The Bounce that is a track's next Undo or Redo step.
@immutable
class BounceStep {
  /// Creates a [BounceStep].
  const new({
    required this.destination,
    required this.sources,
    required this.ready,
  });

  /// The track that received the result.
  final int destination;

  /// The tracks the Bounce cleared; empty when it kept its sources.
  final Set<int> sources;

  /// Whether the step can be taken now. False while a newer edit on one of
  /// its tracks has to be undone first.
  final bool ready;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BounceStep &&
          destination == other.destination &&
          sources.length == other.sources.length &&
          sources.containsAll(other.sources) &&
          ready == other.ready;

  @override
  int get hashCode =>
      Object.hash(destination, Object.hashAllUnordered(sources), ready);

  @override
  String toString() =>
      'BounceStep(destination: $destination, sources: $sources, '
      'ready: $ready)';
}
