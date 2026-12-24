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

  /// Cancels it and changes nothing, unless the result went onto its track
  /// just before: then [outcome] says so.
  void cancel() => _cancel();
}

/// A Bounce that went in: what was rendered, and where it went.
@immutable
class BounceRecord {
  /// Creates a [BounceRecord].
  const new({
    required this.render,
    required this.destination,
    required this.keepSources,
    this.plan,
  });

  /// The sources, length and tail rule.
  final SelectedRender render;

  /// The track that received the result.
  final int destination;

  /// Whether the sources were kept.
  final bool keepSources;

  /// The engine's plan it was made with.
  final SelectedRenderPlan? plan;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BounceRecord &&
          render == other.render &&
          destination == other.destination &&
          keepSources == other.keepSources &&
          plan == other.plan;

  @override
  int get hashCode => Object.hash(render, destination, keepSources, plan);

  @override
  String toString() =>
      'BounceRecord(render: $render, destination: $destination, '
      'keepSources: $keepSources, plan: $plan)';
}
