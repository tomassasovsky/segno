import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// Where the foot Bounce flow is (#1202).
enum FootBounceStep {
  /// The track pedals pick what to bounce.
  sources,

  /// The track pedals pick where the result goes.
  destination,

  /// The result is being made or is going onto its track.
  bouncing,

  /// A Bounce went in, or one was just undone.
  done,
}

/// Why a Bounce changed nothing, or that one went in after the mode was left.
enum FootBounceNotice {
  /// One of its tracks was edited meanwhile.
  tracksChanged,

  /// The result's length does not fit the loop mode.
  modeMismatch,

  /// The result does not fit in memory.
  capacity,

  /// A track records or is armed, or another render runs.
  busy,

  /// Any other refusal.
  failed,

  /// It was already on its way when the player left the mode.
  landed;

  /// The notice for a [result] that is not a success.
  factory of(EngineResult result) => switch (result) {
    EngineResult.tracksChanged => tracksChanged,
    EngineResult.modeMismatch => modeMismatch,
    EngineResult.capacity => capacity,
    EngineResult.notReady || EngineResult.alreadyRunning => busy,
    _ => failed,
  };
}

/// A Bounce that Undo or Redo reaches, and whether it can be taken now.
typedef BounceRecovery = ({BounceRecord bounce, bool ready});

/// What the player has chosen in the Bounce mode, and what the engine says
/// about it.
class FootBounceSelection extends Equatable {
  /// Creates a [FootBounceSelection]; the defaults are a fresh flow.
  const new({
    this.step = FootBounceStep.sources,
    this.render = const SelectedRender(sources: {}),
    this.destination,
    this.keepSources = true,
    this.verdict,
    this.plan,
    this.longestBars,
    this.percent = 0,
    this.route,
    this.undone = false,
    this.undo,
    this.redo,
  });

  /// The step in force.
  final FootBounceStep step;

  /// The chosen sources, length and tail rule.
  final SelectedRender render;

  /// The chosen destination; null before one is chosen.
  final int? destination;

  /// Whether the sources stay after the Bounce.
  final bool keepSources;

  /// The engine's verdict on [render]; null with no source chosen.
  final EngineResult? verdict;

  /// The plan of an accepted [render].
  final SelectedRenderPlan? plan;

  /// The longest source's own length in bars, read when [render] has no plan
  /// and no length was chosen.
  final double? longestBars;

  /// Progress while [FootBounceStep.bouncing], 0 to 100.
  final int percent;

  /// The Bounce [FootBounceStep.done] shows.
  final BounceRecord? route;

  /// Whether [route] was just undone.
  final bool undone;

  /// The Bounce Undo takes back, when there is one.
  final BounceRecovery? undo;

  /// The Bounce a held Undo repeats, when there is one.
  final BounceRecovery? redo;

  /// A copy with the given fields replaced. [clearDestination] forgets the
  /// destination.
  FootBounceSelection copyWith({
    FootBounceStep? step,
    SelectedRender? render,
    int? destination,
    bool clearDestination = false,
    bool? keepSources,
    int? percent,
    BounceRecord? route,
    bool? undone,
  }) => FootBounceSelection(
    step: step ?? this.step,
    render: render ?? this.render,
    destination: clearDestination ? null : destination ?? this.destination,
    keepSources: keepSources ?? this.keepSources,
    verdict: verdict,
    plan: plan,
    longestBars: longestBars,
    percent: percent ?? this.percent,
    route: route ?? this.route,
    undone: undone ?? this.undone,
    undo: undo,
    redo: redo,
  );

  /// This selection with what the engine says now.
  FootBounceSelection reading({
    required EngineResult? verdict,
    required SelectedRenderPlan? plan,
    required double? longestBars,
    required bool undone,
    required BounceRecovery? undo,
    required BounceRecovery? redo,
  }) => FootBounceSelection(
    step: step,
    render: render,
    destination: destination,
    keepSources: keepSources,
    verdict: verdict,
    plan: plan,
    longestBars: longestBars,
    percent: percent,
    route: route,
    undone: undone,
    undo: undo,
    redo: redo,
  );

  /// Whether [other] is the same choice at the same step, whatever the engine
  /// says about it.
  bool chosenAs(FootBounceSelection other) =>
      step == other.step &&
      render == other.render &&
      destination == other.destination &&
      keepSources == other.keepSources &&
      route == other.route &&
      undone == other.undone;

  /// The tracks the face draws as sources.
  Set<int> get shownSources =>
      step == FootBounceStep.done ? route!.render.sources : render.sources;

  /// The track the face draws as the destination.
  int? get shownDestination =>
      step == FootBounceStep.done ? route!.destination : destination;

  @override
  List<Object?> get props => [
    step,
    render,
    destination,
    keepSources,
    verdict,
    plan,
    longestBars,
    percent,
    route,
    undone,
    undo,
    redo,
  ];
}

/// One read model for captions, touch, dispatch and the pedal lights.
class FootBounceProjection extends Equatable {
  /// Creates a complete projection.
  const new({
    required this.selection,
    required this.bank,
    required this.recorded,
    required this.capturing,
    required this.playing,
    required this.transposed,
    required this.hasGrid,
    required this.shorter,
    required this.longer,
  });

  /// What is chosen.
  final FootBounceSelection selection;

  /// The bank the track pedals reach.
  final int bank;

  /// The tracks holding a take.
  final Set<int> recorded;

  /// The tracks recording or overdubbing.
  final Set<int> capturing;

  /// The tracks playing.
  final Set<int> playing;

  /// The tracks heard at another pitch, which a render does not include.
  final Set<int> transposed;

  /// Whether a length can be chosen in bars: there is a tempo.
  final bool hasGrid;

  /// The length one step shorter, in bars; null when there is none.
  final int? shorter;

  /// The length one step longer, in bars; null when there is none.
  final int? longer;

  /// The step in force.
  FootBounceStep get step => selection.step;

  /// Whether the engine can make the chosen render now.
  bool get ready =>
      (selection.verdict?.isOk ?? false) && selection.plan != null;

  /// Whether the destination holds audio the Bounce replaces.
  bool get replaces => recorded.contains(selection.destination);

  /// The track [button] reaches; null for a pedal that is no track's.
  int? channelOf(PedalButton button) {
    final slot = button.index - PedalButton.track1.index;
    return slot < 0 || slot > 3 ? null : bank * 4 + slot;
  }

  /// Whether a press on [button] does something.
  bool enabled(PedalButton button) {
    if (button == PedalButton.mode) return true;
    if (step == FootBounceStep.bouncing) return false;
    final sources = step == FootBounceStep.sources;
    final choosing = step == FootBounceStep.destination;
    switch (button) {
      case PedalButton.recPlay:
        return ready &&
            (sources ||
                choosing &&
                    selection.destination != null &&
                    !capturing.contains(selection.destination));
      case PedalButton.stop:
        return choosing;
      case PedalButton.undo:
        return selection.undo != null || selection.redo != null;
      case PedalButton.clear:
        return true;
      case PedalButton.bank:
        return sources || choosing;
      case PedalButton.track1:
      case PedalButton.track2:
      case PedalButton.track3:
      case PedalButton.track4:
        final channel = channelOf(button)!;
        if (capturing.contains(channel)) return false;
        return choosing ||
            sources &&
                (recorded.contains(channel) ||
                    selection.render.sources.contains(channel));
      case PedalButton.mode:
        return true;
    }
  }

  /// Whether [button]'s light is on.
  bool lit(PedalButton button) {
    final sources = step == FootBounceStep.sources;
    final done = step == FootBounceStep.done;
    return switch (button) {
      PedalButton.mode => true,
      PedalButton.clear =>
        sources
            ? selection.render.tails == RenderTailRule.wrap
            : !done && selection.keepSources,
      PedalButton.bank => bank == 1 && !done,
      PedalButton.recPlay || PedalButton.stop || PedalButton.undo => false,
      _ =>
        sources
            ? selection.render.sources.contains(channelOf(button))
            : selection.shownDestination == channelOf(button),
    };
  }

  @override
  List<Object?> get props => [
    selection,
    bank,
    recorded,
    capturing,
    playing,
    transposed,
    hasGrid,
    shorter,
    longer,
  ];
}

/// Projects [selection] on [looper]; meters never enter equality.
///
/// Once a Bounce runs the track pedals and Bank do nothing, so its bank is
/// the destination's, whichever [bank] was up.
FootBounceProjection projectFootBounce(
  FootBounceSelection selection,
  LooperState looper, {
  required int bank,
}) {
  Set<int> where(bool Function(Track track) test) => {
    for (final track in looper.tracks)
      if (test(track)) track.channel,
  };
  final perBar = looper.transport.framesPerBar(looper.status.sampleRate);
  final hasGrid = selection.plan?.tempoSet ?? perBar != null;
  return FootBounceProjection(
    selection: selection,
    bank: switch (selection.step) {
      FootBounceStep.bouncing ||
      FootBounceStep.done => selection.shownDestination! ~/ 4,
      _ => bank,
    },
    recorded: where((track) => track.hasContent),
    capturing: where((track) => track.isCapturing),
    playing: where((track) => track.state == TrackState.playing),
    transposed: where((track) => track.transpose.effective != 0),
    hasGrid: hasGrid,
    shorter: hasGrid ? _steppedBars(selection, -1) : null,
    longer: hasGrid ? _steppedBars(selection, 1) : null,
  );
}

/// The length [by] one bar from the one in force. With none in force (no
/// common cycle), the longest source's length, rounded up, is the first.
int? _steppedBars(FootBounceSelection selection, int by) {
  final chosen = selection.render.lengthBars;
  // The engine holds a chosen length to its own limit.
  final planned = selection.plan?.bars;
  final now = planned ?? chosen;
  if (now == null) {
    final longest = selection.longestBars;
    return longest == null ? null : math.max(1, (longest - 0.01).ceil());
  }
  // Already too long: only shorter helps.
  if (by > 0 &&
      (selection.verdict == EngineResult.capacity ||
          chosen != null && now + 0.01 < chosen)) {
    return null;
  }
  final next = by > 0 ? (now + 0.01).floor() + 1 : (now - 0.01).ceil() - 1;
  return next < 1 ? null : next;
}
