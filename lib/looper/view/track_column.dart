import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_hold_card.dart' show FootSwap;
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/looper/view/loop_count_words.dart';
import 'package:segno/looper/view/looper_meter_state.dart';
import 'package:segno/looper/view/queued_blink.dart';
import 'package:segno/looper/view/rename_track_dialog.dart';
import 'package:segno/looper/view/reverse_mark.dart';
import 'package:segno/looper/view/take_bar_segments.dart';
import 'package:segno/looper/view/track_capture_count.dart';
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/looper/view/track_ring_body.dart';
import 'package:segno/looper/view/track_wave_body.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart' show TrackView;

/// The boundary a queued (pending) action waits for, as the accepted stage
/// names it inside the track: the engine's quantize grid, or the Sound start
/// that arms a take on the chosen input's signal.
enum QueueTiming {
  /// The next loop top (quantize on with no finer grid).
  loopStart,

  /// The next bar line.
  bar,

  /// The next half note.
  half,

  /// The next quarter note.
  quarter,

  /// The next eighth note.
  eighth,

  /// The next sixteenth note.
  sixteenth,

  /// Sound start: the arm fires on signal at the recording input.
  sound,

  /// The other device's MIDI clock, or its Start.
  clock,

  /// The track's own end, for a stop that waits for it (SEG-201).
  trackEnd,

  /// The end of the fade a stop is made with (SEG-201).
  fadeOut,
}

/// What a queued (pending) action will do when its boundary comes.
enum QueueAction {
  /// Start the track's take.
  record,

  /// Start an overdub pass on the recorded track.
  overdub,

  /// Play: an overdub's punch-out, a take's end, or a stopped track's start.
  play,

  /// Stop the track.
  stop,
}

/// The [QueueAction] [track]'s pending arm fires — read off the engine's own
/// facts (`pendingTrigger`, state, content), never guessed from settings.
///
/// A record arm ends an overdub pass, ends a take (landing it playing, or
/// overdubbing under the rec/dub setting [recDub]), starts a pass on a
/// recorded track, or starts the take on an empty one.
QueueAction queueActionOf(Track track, {required bool recDub}) {
  return switch (track.state) {
    TrackState.overdubbing => QueueAction.play,
    TrackState.recording => recDub ? QueueAction.overdub : QueueAction.play,
    TrackState.playing || TrackState.stopped => QueueAction.overdub,
    TrackState.empty => QueueAction.record,
  };
}

/// The boundary [track]'s pending arm waits for under the live quantize
/// [division].
///
/// Sound start fires on signal; a Song or Band handoff and an overdub's
/// punch-out fire only at the loop top (the engine holds those to the
/// primary's cycle and the layer boundary, never a subdivision), as does a
/// first take that [startsAtLoopTop]; any other grid arm follows the
/// division.
QueueTiming queueTimingOf(
  Track track,
  GridDivision division, {
  bool startsAtLoopTop = false,
}) {
  switch (track.pendingTrigger) {
    case ArmTrigger.sound:
      return QueueTiming.sound;
    // A Song or Band Record waits for the sounding section's end (#1323).
    case ArmTrigger.handoff:
      return QueueTiming.loopStart;
    case ArmTrigger.clock:
      return QueueTiming.clock;
    case ArmTrigger.grid:
    case null:
      break;
  }
  if (track.state == TrackState.overdubbing ||
      (startsAtLoopTop && track.state == TrackState.empty)) {
    return QueueTiming.loopStart;
  }
  return switch (division) {
    GridDivision.off => QueueTiming.loopStart,
    GridDivision.bar => QueueTiming.bar,
    GridDivision.half => QueueTiming.half,
    GridDivision.quarter => QueueTiming.quarter,
    GridDivision.eighth => QueueTiming.eighth,
    GridDivision.sixteenth => QueueTiming.sixteenth,
  };
}

/// The colour [state] draws in on a track column, in the redesign's state
/// code (`LOOK AND FEEL / Tokens`): the sounding states from the theme, so
/// Setup › Appearance's overdub colour and the high-contrast palette reach
/// the column, the quiet ones from the board.
Color trackStateColour(
  StagePalette stagePalette,
  LooperTheme looper,
  LooperMeterState state,
) => switch (state) {
  LooperMeterState.recording ||
  LooperMeterState.overdubbing ||
  LooperMeterState.playing => looper.meterColor(
    state,
    mode: InteractionMode.record,
  ),
  LooperMeterState.stopped => stagePalette.stopped,
  LooperMeterState.muted => stagePalette.mutedState,
  LooperMeterState.empty => stagePalette.empty,
};

/// The FX chip's three readings: drawn when the track's chain is engaged,
/// dimmed when it is bypassed, absent when no effect is assigned.
enum FxChip {
  /// The chain is engaged.
  active,

  /// The chain is bypassed.
  bypassed,

  /// No effect is assigned.
  absent,
}

/// One track column of the redesigned stage (`LOOK AND FEEL / TrackMeter`,
/// `TrackCol`, `TrackRing`): the pedal number, the name and its chips over
/// the loop, drawn as Setup › Appearance's [view] says, with a queued
/// action's cue and the clearing bar over it.
///
/// Tapping the column below the name selects the track, or in Mute does what
/// its pedal does. Tapping the name renames.
class TrackColumn extends StatelessWidget {
  /// Creates a [TrackColumn].
  const new({
    required this.track,
    required this.name,
    required this.selected,
    required this.mode,
    this.view = TrackView.meters,
    this.bars,
    this.beats,
    this.quantizeDiv = GridDivision.off,
    this.recDub = false,
    this.songQueued = false,
    this.startsAtLoopTop = false,
    this.pedalVerb,
    this.clearFill,
    super.key,
  });

  /// The track this column renders — every fact drawn here comes from it
  /// except the meter's level and the playhead.
  ///
  /// **The level comes from the ambient [LooperBloc], for `track.channel`.**
  /// That is the rebuild split (#646/#654/#832): the [TrackPeakMeter] leaf
  /// subscribes to the one moving number itself, so this instance may carry a
  /// tick-stale `peak` and the column still draws correctly — and so a meter
  /// tick redraws a bar instead of this whole column. The playhead is split
  /// off the same way: the bar segments, the wave's playhead and the ring
  /// follow it in their own leaves.
  ///
  /// The cost of that is a real constraint on callers: a column is a LIVE
  /// view, not a function of its argument. Passing a [Track] that is not the
  /// bloc's own track for that channel draws that track's steady facts under
  /// the rig's current level. Such a surface needs its own meter widget, not
  /// this one. Enforced by an assert in [build].
  final Track track;

  /// The track's resolved display name.
  final String name;

  /// Whether this column is selected (the white inner ring).
  final bool selected;

  /// The active system mode (Record vs Mute vs the foot modes).
  final InteractionMode mode;

  /// How the column draws its loop.
  final TrackView view;

  /// The track's length in bars, or `null` when nothing counts them.
  final int? bars;

  /// The track's length in whole beats when its bars are not whole (a Divide
  /// of a sole loop, #1168), else null.
  final int? beats;

  /// The live quantize grid: the queued cue names the boundary a grid arm
  /// resolves to.
  final GridDivision quantizeDiv;

  /// The rec/dub second-press setting: what a queued take-end lands as.
  final bool recDub;

  /// Whether this Song section waits to start at the playing section's next
  /// lap edge (#1077). It wears the queued cue: Play at the loop start.
  final bool songQueued;

  /// Whether a first take armed here waits for the loop's top whatever
  /// Record timing says ([LooperState.takeStartsAtLoopTop]).
  final bool startsAtLoopTop;

  /// What the track's pedal does next, when it is not "select" (`Main`: "A
  /// track pedal shows its action on the column only when it is not select"):
  /// in Mute, and in a Song or Band.
  final String? pedalVerb;

  /// The held pedal clearing this track, while it is held; null when
  /// nothing clears it.
  final TrackClearHold? clearFill;

  /// The column's corner radius.
  static const double radius = 18;

  /// The inset from the column's edge to its content.
  static const double padding = 16;

  /// The gap between the column's rows.
  static const double gap = 12;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final looper = Theme.of(context).extension<LooperTheme>()!;
    final bloc = context.read<LooperBloc>();
    assert(
      () {
        final live = bloc.state.tracks.where((t) => t.channel == track.channel);
        if (live.length != 1) return false;
        return live.first == track;
      }(),
      'TrackColumn was given a Track the ambient LooperBloc does not hold '
      '(channel ${track.channel}). A column is a live view of that bloc, not '
      'a function of its argument — see TrackColumn.track.',
    );

    final meterState = looperMeterStateOf(track.state, muted: track.muted);
    final colour = trackStateColour(context.stagePalette, looper, meterState);
    final stateWord = switch (meterState) {
      LooperMeterState.empty => l10n.trackStateEmpty,
      LooperMeterState.recording => l10n.trackStateRecording,
      LooperMeterState.overdubbing => l10n.trackStateOverdubbing,
      LooperMeterState.playing => l10n.trackStatePlaying,
      LooperMeterState.stopped => l10n.trackStateStopped,
      LooperMeterState.muted => l10n.trackStateMuted,
    };
    final fx = track.effects.isEmpty
        ? FxChip.absent
        : watchFxChainOn(
            context,
            FxAddress(stage: FxStage.track, index: track.channel),
          )
        ? FxChip.active
        : FxChip.bypassed;
    final transpose = track.hasContent && track.transpose.stored != 0
        ? (
            semitones: track.transpose.stored,
            status: transposeStatusOf(
              track,
              bypassed: context.select<LooperBloc, bool>(
                (bloc) => bloc.state.transposeBypass,
              ),
            ),
          )
        : null;
    final wait = track.wait;
    final queued = track.pending || songQueued || wait != null;
    final (queueAction, queueTiming) = switch (wait) {
      TrackWait.start => (QueueAction.play, QueueTiming.loopStart),
      TrackWait.end => (QueueAction.stop, QueueTiming.trackEnd),
      TrackWait.fade => (QueueAction.stop, QueueTiming.fadeOut),
      null when track.pending => (
        queueActionOf(track, recDub: recDub),
        queueTimingOf(track, quantizeDiv, startsAtLoopTop: startsAtLoopTop),
      ),
      null => (QueueAction.play, QueueTiming.loopStart),
    };
    final recording = looper.meterColor(
      LooperMeterState.recording,
      mode: InteractionMode.record,
    );
    final queueColour = switch (queueAction) {
      QueueAction.record => recording,
      QueueAction.overdub => trackStateColour(
        context.stagePalette,
        looper,
        LooperMeterState.overdubbing,
      ),
      QueueAction.play => trackStateColour(
        context.stagePalette,
        looper,
        LooperMeterState.playing,
      ),
      QueueAction.stop => trackStateColour(
        context.stagePalette,
        looper,
        LooperMeterState.stopped,
      ),
    };

    // A message this track caused takes the meter's or the wave's place for as
    // long as it is up (#1562), and steps aside for a queued action's cue. The
    // Meters view keeps its segments, bars and layers, and the Rings view its
    // whole ring, with the message under it.
    final body = switch (view) {
      TrackView.meters => TrackMeterBody(
        track: track,
        state: meterState,
        colour: colour,
        bars: bars,
        beats: beats,
        selected: selected,
        queued: queued,
      ),
      TrackView.waves => TrackNotice(
        channel: track.channel,
        yields: queued,
        child: ReverseMarked(
          reversed: track.reversed,
          child: TrackWaveBody(
            track: track,
            state: meterState,
            colour: colour,
            bars: bars,
          ),
        ),
      ),
      TrackView.rings => TrackNotice(
        channel: track.channel,
        yields: queued,
        under: TrackRingBody.size,
        child: ReverseMarked(
          reversed: track.reversed,
          child: Center(
            child: TrackRingBody(
              track: track,
              state: meterState,
              colour: colour,
              bars: bars,
              beats: beats,
            ),
          ),
        ),
      ),
    };

    // A message this track caused rings the column (SEG-230).
    return TrackNoticeRing(
      channel: track.channel,
      child: TrackColumnFrame(
        key: Key('tracks_column_${track.channel}'),
        state: meterState,
        selected: selected,
        // A touch anywhere on the column dims its content at once and eases
        // it back on release (rule 10); the frame and its selection ring stay
        // as they are.
        child: PressDim(
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: padding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // The header holds the inset above it and the gap below
                    // it, so the FX chip's touch area can reach into both.
                    Stack(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            padding,
                            padding,
                            padding,
                            gap,
                          ),
                          child: TrackColumnHeader(
                            channel: track.channel,
                            name: name,
                            muted: meterState == LooperMeterState.muted,
                            fx: fx,
                            onToggleMute: () =>
                                bloc.add(LooperMuteToggled(track.channel)),
                            // Rings leaves out a section's next action, but
                            // never that a pedal mutes.
                            pedalVerb:
                                view == TrackView.rings &&
                                    mode != InteractionMode.mute
                                ? null
                                : pedalVerb,
                          ),
                        ),
                        if (fx != FxChip.absent)
                          _FxTouch(channel: track.channel, name: name, fx: fx),
                      ],
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: padding,
                        ),
                        child: FocusableTapTarget(
                          key: Key('tracks_tile_${track.channel}'),
                          // The tile hides its own text from a screen reader,
                          // so its name carries the loop's bars and layers too.
                          semanticLabel: [
                            switch (mode) {
                              InteractionMode.record => l10n.a11yTrackTile(
                                name,
                                stateWord,
                              ),
                              // A tap here is the pedal's press, not a select.
                              InteractionMode.mute => [
                                name,
                                stateWord,
                                ?pedalVerb,
                              ].join(', '),
                              _ => l10n.a11yTrackTileCustom(name, stateWord),
                            },
                            if (track.reversed) l10n.footReverseOn,
                            if (meterState != LooperMeterState.empty)
                              l10n.a11yStageTrackMeta(
                                track.channel + 1,
                                loopCountWords(
                                  l10n,
                                  bars: bars,
                                  beats: beats,
                                ).spoken,
                                l10n.stageLayersFigure(track.layers),
                              ),
                            if (transpose != null)
                              l10n.a11yTransposeMarker(
                                transpose.status.name,
                                transposeFigure(transpose.semitones),
                              ),
                          ].join(', '),
                          selected: selected,
                          borderRadius: 10,
                          focusColor: context.stagePalette.focus,
                          onTap: () {
                            final control = context.read<ControlCubit>();
                            if (mode == InteractionMode.mute) {
                              control.trackPressed(track.channel);
                            } else {
                              // Record/Play operates the selected track.
                              control.selectTrack(track.channel);
                            }
                          },
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              body,
                              // In the loop's corner, not the header: a
                              // section's word chip leaves no room there.
                              if (transpose != null)
                                Positioned(
                                  left: gap,
                                  bottom: gap,
                                  child: TrackNoticeYield(
                                    channel: track.channel,
                                    yields: queued,
                                    child: TransposeChip(
                                      key: Key(
                                        'tracks_transpose_${track.channel}',
                                      ),
                                      semitones: transpose.semitones,
                                      status: transpose.status,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (queued)
                Align(
                  // The cue's centre sits at 52% of the column (54% on Waves).
                  alignment: Alignment(
                    0,
                    view == TrackView.waves ? 0.08 : 0.04,
                  ),
                  child: QueuedCue(
                    key: Key('tracks_queued_${track.channel}'),
                    action: queueActionLabel(l10n, queueAction),
                    timing: queueTiming,
                    channel: track.channel,
                    colour: queueColour,
                    cardAlpha: view == TrackView.waves ? 0.9 : 0.92,
                  ),
                ),
              if (clearFill case final fill?)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ClearingBar(
                    key: Key('tracks_clearing_${track.channel}'),
                    name: name,
                    fillTime: fill.fillTime,
                    elapsed: fill.elapsed,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The board's wording for a [QueueAction].
String queueActionLabel(AppLocalizations l10n, QueueAction action) =>
    switch (action) {
      QueueAction.record => l10n.stageQueueRecord,
      QueueAction.overdub => l10n.stageQueueOverdub,
      QueueAction.play => l10n.stageQueuePlay,
      QueueAction.stop => l10n.stageQueueStop,
    };

/// The wording for a [QueueTiming] when the beats left are not known.
String queueTimingLabel(AppLocalizations l10n, QueueTiming timing) =>
    switch (timing) {
      QueueTiming.loopStart => l10n.stageQueueLoopStart,
      QueueTiming.bar => l10n.stageQueueNextBar,
      QueueTiming.half => l10n.stageQueueHalf,
      QueueTiming.quarter => l10n.stageQueueQuarter,
      QueueTiming.eighth => l10n.stageQueueEighth,
      QueueTiming.sixteenth => l10n.stageQueueSixteenth,
      QueueTiming.sound => l10n.stageQueueSound,
      QueueTiming.clock => l10n.stageClockWaiting,
      QueueTiming.trackEnd => l10n.stageQueueTrackEnd,
      QueueTiming.fadeOut => l10n.stageQueueFadingOut,
    };

/// The column's ground, edge and selection ring by state (the boards'
/// `bg`, `border` and `shadow`): recording and overdub tint the top and
/// take a 3 px edge in their colour, an empty track a 2 px dashed edge, and
/// the selected column a 4 px white ring inside its edge.
class TrackColumnFrame extends StatelessWidget {
  /// Creates a [TrackColumnFrame].
  const new({
    required this.state,
    required this.selected,
    required this.child,
    super.key,
  });

  /// The track's state.
  final LooperMeterState state;

  /// Whether the column is selected.
  final bool selected;

  /// The column's content.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final looper = Theme.of(context).extension<LooperTheme>()!;
    final colour = trackStateColour(context.stagePalette, looper, state);
    final recordingColour = trackStateColour(
      context.stagePalette,
      looper,
      LooperMeterState.recording,
    );
    final tinted =
        state == LooperMeterState.recording ||
        state == LooperMeterState.overdubbing;
    // An overdub drawn in red (Appearance › Overdub colour) tints red too.
    final tint =
        state == LooperMeterState.recording || colour == recordingColour
        ? context.stagePalette.recordingTint
        : context.stagePalette.overdubTint;
    final edgeWidth = tinted ? 3.0 : 2.0;
    final edge = tinted ? colour : context.stagePalette.columnEdge;
    final dashed = state == LooperMeterState.empty;
    const outer = BorderRadius.all(Radius.circular(TrackColumn.radius));
    final inner = BorderRadius.circular(TrackColumn.radius - edgeWidth);
    return CustomPaint(
      foregroundPainter: dashed
          ? _DashedEdgePainter(
              colour: context.stagePalette.empty,
              width: 2,
              radius: TrackColumn.radius,
            )
          : null,
      child: Container(
        decoration: BoxDecoration(
          color: tinted ? null : context.stagePalette.surface,
          gradient: tinted
              ? LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [tint, context.stagePalette.surface],
                  stops: [
                    0,
                    if (state == LooperMeterState.recording) 0.55 else 0.5,
                  ],
                )
              : null,
          borderRadius: outer,
          border: dashed ? null : Border.all(color: edge, width: edgeWidth),
        ),
        // The dashed edge is painted over the column; the content keeps the
        // same inset a solid 2 px edge gives it.
        padding: dashed ? const EdgeInsets.all(2) : null,
        foregroundDecoration: selected
            ? BoxDecoration(
                borderRadius: inner,
                border: Border.all(color: context.stagePalette.ink, width: 4),
              )
            : null,
        child: ClipRRect(borderRadius: inner, child: child),
      ),
    );
  }
}

/// A rounded rectangle's edge in dashes, as a CSS `dashed` border draws it:
/// dashes three widths long with gaps of the same.
class _DashedEdgePainter extends CustomPainter {
  const new({required this.colour, required this.width, required this.radius});

  final Color colour;
  final double width;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = colour
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    final rect = (Offset.zero & size).deflate(width / 2);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final dash = width * 3;
    // One path of every dash: a draw for each made hundreds a frame.
    final dashes = Path();
    for (final metric in path.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += dash * 2) {
        dashes.addPath(metric.extractPath(at, at + dash), Offset.zero);
      }
    }
    canvas.drawPath(dashes, paint);
  }

  @override
  bool shouldRepaint(_DashedEdgePainter oldDelegate) =>
      oldDelegate.colour != colour ||
      oldDelegate.width != width ||
      oldDelegate.radius != radius;
}

/// The column's top row (`TrackMeter`, header option B): the track pedal's
/// number, the name (tap to rename) with all the room that is left, and the
/// 44 px chips after it. In Mute, and in a Song or Band, the pedal's next
/// action is a word chip (Mute, Record, Play next). A muted track wears the
/// white speaker-off square, and a press on it unmutes. Then FX.
class TrackColumnHeader extends StatelessWidget {
  /// Creates a [TrackColumnHeader].
  const new({
    required this.channel,
    required this.name,
    required this.muted,
    required this.fx,
    this.onToggleMute,
    this.pedalVerb,
    super.key,
  });

  /// The track's channel.
  final int channel;

  /// The track's name.
  final String name;

  /// Whether the track is muted: the name dims and the white square shows.
  final bool muted;

  /// The FX chip's reading.
  final FxChip fx;

  /// Mutes or unmutes the track; null draws the chips without a press.
  final VoidCallback? onToggleMute;

  /// What the pedal does next, as a word chip.
  final String? pedalVerb;

  /// Every header box's height, and the number's and mute's side.
  static const double boxSize = 44;

  /// The FX chip's width.
  static const double fxWidth = 56;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      spacing: 12,
      children: [
        Semantics(
          label: l10n.a11yTrackPedal(channel + 1),
          child: ExcludeSemantics(
            child: Container(
              width: boxSize,
              height: boxSize,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: context.stagePalette.numberEdge,
                  width: 2,
                ),
              ),
              child: AppText(
                '${channel + 1}',
                maxLines: 1,
                style: TextStyle(
                  fontFamily: SurfaceTheme.displayFont,
                  color: context.stagePalette.inkSoft,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FocusableTapTarget(
              key: Key('tracks_name_$channel'),
              semanticLabel: l10n.a11yRenameTrack(name),
              focusColor: context.stagePalette.focus,
              onTap: () => showRenameTrackDialog(
                context: context,
                cubit: context.read<TracksCubit>(),
                channel: channel,
                current: name,
              ),
              child: AppText(
                name,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: SurfaceTheme.displayFont,
                  color: muted
                      ? context.stagePalette.inkDim
                      : context.stagePalette.ink,
                  fontSize: 44,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.44,
                  height: 1.05,
                ),
              ),
            ),
          ),
        ),
        // The board's order: the pedal's word, the mute square, then FX.
        if (pedalVerb case final verb?)
          _PedalVerbChip(key: Key('tracks_verb_$channel'), verb: verb),
        if (muted)
          MuteChip(
            key: Key('tracks_mute_$channel'),
            name: name,
            onTap: onToggleMute,
          ),
        if (fx != FxChip.absent)
          _FxChip(key: Key('tracks_fx_$channel'), fx: fx),
      ],
    );
  }
}

/// The 44 px mute button on a muted column's header: the white
/// speaker-off square, and a press unmutes.
class MuteChip extends StatelessWidget {
  /// Creates a [MuteChip].
  const new({required this.name, this.onTap, super.key});

  /// The track's name, for the spoken label.
  final String name;

  /// Unmutes the track.
  final VoidCallback? onTap;

  @override
  // The column's own press dim covers the chip: one dim, not two.
  Widget build(BuildContext context) => FocusableTapTarget(
    semanticLabel: context.l10n.a11yUnmuteTrack(name),
    focusColor: context.stagePalette.focus,
    borderRadius: 10,
    onTap: onTap,
    child: Container(
      width: TrackColumnHeader.boxSize,
      height: TrackColumnHeader.boxSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.stagePalette.ink,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.stagePalette.ink, width: 2),
      ),
      child: SizedBox.square(
        dimension: 28,
        child: CustomPaint(
          painter: SpeakerPainter(colour: context.stagePalette.ground),
        ),
      ),
    ),
  );
}

/// The board's speaker-off glyph in a 24-unit box, 2.4 wide, round caps
/// and joins: the body `M4 9h4l5-4v14l-5-4H4z`, then the cross
/// `M17 9l5 6M22 9l-5 6`.
class SpeakerPainter extends CustomPainter {
  /// Creates a [SpeakerPainter].
  const new({required this.colour});

  /// The stroke colour.
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = colour
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas
      ..drawPath(
        Path()
          ..moveTo(4, 9)
          ..lineTo(8, 9)
          ..lineTo(13, 5)
          ..lineTo(13, 19)
          ..lineTo(8, 15)
          ..lineTo(4, 15)
          ..close(),
        paint,
      )
      ..drawLine(const Offset(17, 9), const Offset(22, 15), paint)
      ..drawLine(const Offset(22, 9), const Offset(17, 15), paint);
  }

  @override
  bool shouldRepaint(SpeakerPainter oldDelegate) =>
      oldDelegate.colour != colour;
}

/// The pedal's next action as words (`TrackMeter`): the chips' family, 44
/// high, a neutral outline, because colour marks a state, never a button. The
/// words cross-fade when the action changes, and the outline follows their
/// width.
class _PedalVerbChip extends StatelessWidget {
  const new({required this.verb, super.key});

  final String verb;

  @override
  Widget build(BuildContext context) => Container(
    height: TrackColumnHeader.boxSize,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: context.stagePalette.inkSoft, width: 2),
    ),
    child: AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      child: FootSwap(
        child: AppText(
          verb,
          key: ValueKey(verb),
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: context.stagePalette.inkSoft,
            fontSize: 24,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    ),
  );
}

/// The touch area over a column's FX chip, 68 by 64 round the 56 by 44 it
/// draws: a tap opens the track's effects in the edit panel. It keeps its
/// centre on the chip's whatever the header row's height, which follows the
/// name's font. It ends above the tile, and the column's own press dim covers
/// it.
class _FxTouch extends StatelessWidget {
  const new({required this.channel, required this.name, required this.fx});

  final int channel;
  final String name;
  final FxChip fx;

  /// The room past the chip on its left and right.
  static const double _side = 6;

  /// The room past the chip above and below it.
  static const double _over = 10;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Positioned(
      // As far past the row above it as below it, so the centre is the row's.
      top: TrackColumn.padding - TrackColumn.gap,
      bottom: 0,
      right: TrackColumn.padding - _side,
      width: TrackColumnHeader.fxWidth + 2 * _side,
      child: Center(
        child: SizedBox(
          height: TrackColumnHeader.boxSize + 2 * _over,
          child: FocusableTapTarget(
            key: Key('tracks_fx_open_$channel'),
            semanticLabel: [
              name,
              if (fx == FxChip.active)
                l10n.a11yStageFxActive
              else
                l10n.a11yStageFxBypassed,
            ].join(', '),
            borderRadius: 14,
            focusColor: context.stagePalette.focus,
            onTap: () => unawaited(
              openFx(destination: FxDestination.recordedTrack(channel)),
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

/// The Transpose chip (#1179), `+2 st` in the FX chip's look: lit while the
/// pitch is heard and dimmed while Transpose is bypassed, as FX is. While the
/// render is on its way `…` stands for the unit, and a pitch the engine gave
/// up on reads in the warning colour. It lies over the loop, so it is filled.
/// The column's own name speaks for it.
class TransposeChip extends StatelessWidget {
  /// Creates a [TransposeChip].
  const new({required this.semitones, required this.status, super.key});

  /// The track's stored pitch.
  final int semitones;

  /// What is heard of it.
  final TransposeStatus status;

  /// The widest figure's (`−12 st`), so a step moves nothing.
  static const double width = 88;

  @override
  Widget build(BuildContext context) {
    final palette = context.stagePalette;
    final (edge, ink) = switch (status) {
      TransposeStatus.sounding => (palette.chipEdge, palette.inkSoft),
      TransposeStatus.pending => (palette.line, palette.inkSoft),
      TransposeStatus.bypassed => (palette.line, palette.empty),
      TransposeStatus.refused => (
        context.surface.warning,
        context.surface.warning,
      ),
    };
    final style = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: ink,
      fontSize: 24,
      fontWeight: FontWeight.w800,
      height: 1,
    );
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: TrackColumnHeader.boxSize,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: palette.well,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: edge, width: 2),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            spacing: 4,
            children: [
              AppText(transposeFigure(semitones), maxLines: 1, style: style),
              AppText(
                status == TransposeStatus.pending
                    ? '…'
                    : context.l10n.footTransposeUnit,
                maxLines: 1,
                style: style.copyWith(fontSize: 16),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The FX chip, 56 by 44: drawn while the track's chain is engaged, dimmed
/// while it is bypassed. [_FxTouch] speaks for it.
class _FxChip extends StatelessWidget {
  const new({required this.fx, super.key});

  final FxChip fx;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final active = fx == FxChip.active;
    return ExcludeSemantics(
      child: Container(
        width: TrackColumnHeader.fxWidth,
        height: TrackColumnHeader.boxSize,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active
                ? context.stagePalette.chipEdge
                : context.stagePalette.line,
            width: 2,
          ),
        ),
        child: AppText(
          l10n.stageFxMarker,
          maxLines: 1,
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: active
                ? context.stagePalette.inkSoft
                : context.stagePalette.empty,
            fontSize: 24,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// The Meters view's body (`LOOK AND FEEL / TrackMeter`): one segment per
/// bar filling as the loop goes, the bars and layers, and the level meter
/// with its dB marks.
class TrackMeterBody extends StatelessWidget {
  /// Creates a [TrackMeterBody].
  const new({
    required this.track,
    required this.state,
    required this.colour,
    required this.bars,
    required this.beats,
    required this.selected,
    required this.queued,
    super.key,
  });

  /// The track.
  final Track track;

  /// The track's state.
  final LooperMeterState state;

  /// The state's colour.
  final Color colour;

  /// The track's length in bars, or null.
  final int? bars;

  /// The track's length in beats when its bars are not whole, or null.
  final int? beats;

  /// Whether the track is selected, so an empty one shows its input.
  final bool selected;

  /// Whether an action waits on the track: its cue wins over a message, and
  /// takes the place of the stopped mark.
  final bool queued;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final looper = Theme.of(context).extension<LooperTheme>()!;
    final gradient = looper.stageMeterGradient(state);
    final empty = state == LooperMeterState.empty;
    // The meter shows what the track captures while it records, and what it
    // would capture while it is the empty track Record/Play records next: the
    // selected one, or one with a record arm waiting (#1936). An overdub
    // shows the loop and the layer it adds together (#1955). Every other
    // track shows its playback.
    final source = switch (track.state) {
      TrackState.recording => MeterSource.input,
      TrackState.overdubbing => MeterSource.both,
      TrackState.empty when selected || track.pending => MeterSource.input,
      TrackState.empty ||
      TrackState.playing ||
      TrackState.stopped => MeterSource.playback,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: TrackColumn.gap,
      children: [
        if (track.state == TrackState.recording)
          TakeBarSegments(
            key: Key('tracks_progress_${track.channel}'),
            channel: track.channel,
            colour: colour,
          )
        else
          TrackBarSegments(
            key: Key('tracks_progress_${track.channel}'),
            channel: track.channel,
            state: state,
            colour: colour,
            bars: bars,
          ),
        if (!empty)
          TrackCountRow(
            channel: track.channel,
            recording: track.state == TrackState.recording,
            bars: bars,
            beats: beats,
            layers: track.layers,
          ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ColoredBox(
              color: context.stagePalette.well,
              // The message takes the well alone (NoticeDetect, SEG-226).
              child: TrackNotice(
                channel: track.channel,
                yields: queued,
                child: ReverseMarked(
                  reversed: track.reversed,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // The one part of the column a level tick redraws: the
                      // bar follows this channel's peak itself
                      // (#646/#654/#832).
                      TrackPeakMeter(
                        channel: track.channel,
                        color: gradient.top,
                        bottomColor: gradient.bottom,
                        hasContent: track.hasContent,
                        // A stopped track's well is empty on the
                        // board (`TrackMeter`: no level while stopped),
                        // so the level falls with the engine's instead
                        // of holding.
                        frozen: false,
                        clipColor: looper.recordColor,
                        source: source,
                        scale: stageMeterFill,
                      ),
                      const MeterMarks(),
                      if (empty && source == MeterSource.playback)
                        _EmptyHint(text: l10n.stageTrackEmpty),
                      if (state == LooperMeterState.stopped && !queued)
                        _StoppedMark(
                          key: Key('tracks_stopped_${track.channel}'),
                          text: l10n.stageTrackStopped,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The meter's dB marks: a dark line across the well at each, its figure
/// above the line at the right.
class MeterMarks extends StatelessWidget {
  /// Creates the [MeterMarks].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight;
            return Stack(
              children: [
                for (final mark in kStageMeterMarks) ...[
                  Positioned(
                    left: 0,
                    right: 0,
                    top: height * (1 - mark.height),
                    height: 1,
                    child: ColoredBox(color: context.stagePalette.meterMark),
                  ),
                  Positioned(
                    right: 8,
                    // Above its line: the board's translateY(-110%) of a 16 px
                    // line of text.
                    bottom: height * mark.height + 0.1 * _markLine,
                    child: AppText(
                      mark.db == 0
                          ? l10n.stageMeterZeroDb
                          : '−${(-mark.db).round()}',
                      maxLines: 1,
                      style: TextStyle(
                        fontFamily: SurfaceTheme.displayFont,
                        color: context.stagePalette.meterMarkText,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        height: _markLine / 16,
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  static const double _markLine = 19;
}

/// A stopped track's well (`TrackMeter`, stopped option 1): a 34 px grey
/// stop square with the word under it, centred.
class _StoppedMark extends StatelessWidget {
  const new({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        SizedBox.square(
          dimension: 34,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.stagePalette.chipEdge,
              borderRadius: const BorderRadius.all(Radius.circular(6)),
            ),
          ),
        ),
        AppText(
          text,
          maxLines: 1,
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: context.stagePalette.inkSoft,
            fontSize: 32,
            fontWeight: FontWeight.w800,
            height: 1.2,
          ),
        ),
      ],
    ),
  );
}

/// The hint centred in an empty track's well.
class _EmptyHint extends StatelessWidget {
  const new({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Center(
      child: AppText(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.stagePalette.inkDim,
          fontSize: 24,
          height: 1.35,
        ),
      ),
    ),
  );
}

/// The hint centred in an empty track's well, for the other views.
class TrackEmptyHint extends StatelessWidget {
  /// Creates a [TrackEmptyHint].
  const new({super.key});

  @override
  Widget build(BuildContext context) =>
      _EmptyHint(text: context.l10n.stageTrackEmpty);
}

/// The bars and layers under the segments: `4 bars` at the left, `3 layers`
/// at the right, each figure white and bold over its grey unit. A recording
/// track counts its take as it goes (`3 bars so far`).
class TrackCountRow extends StatelessWidget {
  /// Creates a [TrackCountRow].
  const new({
    required this.channel,
    required this.recording,
    required this.bars,
    required this.beats,
    required this.layers,
    super.key,
  });

  /// The track's channel.
  final int channel;

  /// Whether the track records its take.
  final bool recording;

  /// The track's bars, or null.
  final int? bars;

  /// The track's beats when its bars are not whole, or null.
  final int? beats;

  /// The track's layers.
  final int layers;

  /// The unit's style.
  static TextStyle unitStyle(BuildContext context) => TextStyle(
    fontFamily: SurfaceTheme.displayFont,
    color: context.stagePalette.muted,
    fontSize: 22,
    fontFeatures: const [FontFeature.tabularFigures()],
    height: 1.2,
  );

  /// The figure's style.
  static TextStyle figureStyle(BuildContext context) => TextStyle(
    fontFamily: SurfaceTheme.displayFont,
    color: context.stagePalette.ink,
    fontSize: 22,
    fontWeight: FontWeight.w700,
    fontFeatures: const [FontFeature.tabularFigures()],
    height: 1.2,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = loopCountWords(l10n, bars: bars, beats: beats);
    // Read out with the column's own name (see [TrackColumn]).
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Expanded(
              child: recording
                  ? TrackCaptureCount(
                      channel: channel,
                      figureStyle: figureStyle(context),
                      unitStyle: unitStyle(context),
                    )
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: CountFigure(
                        key: Key('tracks_bars_$channel'),
                        figure: count.figure,
                        unit: count.unit,
                        figureStyle: figureStyle(context),
                        unitStyle: unitStyle(context),
                      ),
                    ),
            ),
            // The layers take what they need, up to half a narrow column;
            // the bars take the rest.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth / 2),
              child: CountFigure(
                key: Key('tracks_layers_$channel'),
                figure: '$layers',
                unit: l10n.stageLayersUnit(layers),
                figureStyle: figureStyle(context),
                unitStyle: unitStyle(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The loop's bars as segments, filling as the loop goes (the Meters
/// board's `segs`): one per bar of a recorded loop, done bars full and the
/// bar under the playhead filling; all full and grey while stopped; one
/// empty segment on an empty track. A loop longer than [maxSegments] bars
/// draws [maxSegments], each an equal share. A take that records draws
/// [TakeBarSegments] in their place.
///
/// A leaf on the live playheads, like [TrackPeakMeter] on the levels.
class TrackBarSegments extends StatelessWidget {
  /// Creates a [TrackBarSegments].
  const new({
    required this.channel,
    required this.state,
    required this.colour,
    required this.bars,
    super.key,
  });

  /// The track's channel.
  final int channel;

  /// The track's state.
  final LooperMeterState state;

  /// The state's colour, the segments' fill.
  final Color colour;

  /// The loop's bars, or null when nothing counts them.
  final int? bars;

  /// The most segments drawn.
  static const int maxSegments = 16;

  /// The segments' height.
  static const double height = 18;

  @override
  Widget build(BuildContext context) {
    final count = switch (state) {
      LooperMeterState.empty => 1,
      _ => math.min(math.max(bars ?? 1, 1), maxSegments),
    };
    if (state == LooperMeterState.empty || state == LooperMeterState.stopped) {
      return BarSegmentRow(
        count: count,
        progress: state == LooperMeterState.stopped ? 1 : 0,
        colour: state == LooperMeterState.stopped
            ? context.stagePalette.segmentStopped
            : colour,
        ground: state == LooperMeterState.empty
            ? context.stagePalette.segmentEmpty
            : context.stagePalette.segment,
      );
    }
    return LivePlayhead<double>(
      key: ValueKey(channel),
      select: (playhead) => playhead.track(channel),
      builder: (context, progress) => BarSegmentRow(
        count: count,
        progress: progress,
        colour: colour,
        ground: context.stagePalette.segment,
      ),
    );
  }
}

/// A row of [count] bar segments, filled to [progress] of the whole: the
/// bars behind the playhead full, the one under it part-filled.
class BarSegmentRow extends StatelessWidget {
  /// Creates a [BarSegmentRow].
  const new({
    required this.count,
    required this.progress,
    required this.colour,
    required this.ground,
    super.key,
  });

  /// The segments.
  final int count;

  /// How far along the whole row the fill reaches (`0..1`).
  final double progress;

  /// The fill's colour.
  final Color colour;

  /// The segments' ground.
  final Color ground;

  @override
  Widget build(BuildContext context) {
    final position = progress.clamp(0.0, 1.0) * count;
    return Semantics(
      label: '${(progress * 100).round()}%',
      child: SizedBox(
        height: TrackBarSegments.height,
        child: Row(
          spacing: 6,
          children: [
            for (var i = 0; i < count; i++)
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: ColoredBox(
                    color: ground,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: (position - i).clamp(0.0, 1.0),
                        heightFactor: 1,
                        child: ColoredBox(color: colour),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A queued action's card over its column: the action in the colour the
/// track will turn, blinking on the beat (on for the beat's first half, a
/// quarter bright for its second), over when it fires: the beats left when
/// the grid counts them, else the boundary it waits for. Takes no tap: the
/// column under it keeps the gesture, so a second press still cancels the
/// arm.
class QueuedCue extends StatelessWidget {
  /// Creates a [QueuedCue].
  const new({
    required this.action,
    required this.timing,
    required this.colour,
    required this.channel,
    this.cardAlpha = 0.92,
    super.key,
  });

  /// The action, in words.
  final String action;

  /// The boundary it waits for.
  final QueueTiming timing;

  /// The colour the track will turn.
  final Color colour;

  /// The track that waits.
  final int channel;

  /// The card's opacity over the column.
  final double cardAlpha;

  /// The card's width.
  static const double width = 320;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: width,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.stagePalette.ground.withValues(alpha: cardAlpha),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colour, width: 3),
        ),
        child: _QueuedWhen(
          timing: timing,
          channel: channel,
          builder: (when) => Semantics(
            label: context.l10n.a11yTrackQueued(action, when),
            child: ExcludeSemantics(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  QueuedBlink(
                    child: AppText(
                      action,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      style: TextStyle(
                        fontFamily: SurfaceTheme.displayFont,
                        color: colour,
                        fontSize: 40,
                        fontWeight: FontWeight.w800,
                        height: 1.05,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  AppText(
                    when,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      fontFamily: SurfaceTheme.displayFont,
                      color: context.stagePalette.inkSoft,
                      fontSize: 22,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// When a queued action fires, in words: `starts in 2 beats` at the next bar
/// (from the beat the transport is on) or at the loop's start (from the
/// primary loop's playhead), `stops in 2 beats` at the track's own end, else
/// the boundary's name.
class _QueuedWhen extends StatelessWidget {
  const new({
    required this.timing,
    required this.channel,
    required this.builder,
  });

  final QueueTiming timing;
  final int channel;
  final Widget Function(String when) builder;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (timing == QueueTiming.clock) {
      // With the clock there, what is left to come is the device's Play.
      final synced = context.select<LooperBloc, bool>(
        (bloc) => bloc.state.transport.clock.state == ClockState.synced,
      );
      return builder(
        synced ? l10n.stageQueueClockPlay : l10n.stageClockWaiting,
      );
    }
    final grid = context.select<LooperBloc, (int, int, int, bool)>((bloc) {
      final transport = bloc.state.transport;
      return (
        transport.tsNum,
        transport.currentBeat,
        transport.loopBeats,
        transport.tempoBpm > 0 && transport.hasLoop,
      );
    });
    final (tsNum, beat, loopBeats, counting) = grid;
    final fallback = queueTimingLabel(l10n, timing);
    if (!counting) return builder(fallback);
    switch (timing) {
      // The last bar of a loop that is not whole bars ends at its start.
      case QueueTiming.bar when tsNum > 0 && loopBeats % tsNum != 0:
        return _BeatsToLoopStart(
          loopBeats: loopBeats,
          builder: (left) =>
              builder(l10n.stageQueueStartsIn(math.min(tsNum - beat, left))),
        );
      case QueueTiming.bar when tsNum > 0:
        return builder(l10n.stageQueueStartsIn(tsNum - beat));
      case QueueTiming.loopStart when loopBeats > 0:
        return _BeatsToLoopStart(
          loopBeats: loopBeats,
          builder: (left) => builder(l10n.stageQueueStartsIn(left)),
        );
      case QueueTiming.trackEnd:
        final repository = context.read<LooperRepository>();
        return LivePlayhead<int>(
          key: ValueKey((channel, loopBeats)),
          select: (_) => repository.beatsToPassEnd(channel),
          builder: (context, left) =>
              builder(left > 0 ? l10n.stageQueueStopsIn(left) : fallback),
        );
      case _:
        return builder(fallback);
    }
  }
}

/// Counts the beats left until the primary loop starts again, from its
/// playhead.
class _BeatsToLoopStart extends StatelessWidget {
  const new({required this.loopBeats, required this.builder});

  final int loopBeats;
  final Widget Function(int left) builder;

  @override
  Widget build(BuildContext context) => LivePlayhead<int>(
    key: ValueKey(loopBeats),
    select: (playhead) => math.max(1, ((1 - playhead.loop) * loopBeats).ceil()),
    builder: (context, left) => builder(left),
  );
}

/// The bar along the column's foot while a held pedal clears the track: what
/// is being cleared, and a white fill that reaches the end as the hold does.
class ClearingBar extends StatefulWidget {
  /// Creates a [ClearingBar].
  const new({
    required this.name,
    required this.fillTime,
    this.elapsed = Duration.zero,
    super.key,
  });

  /// The track's name.
  final String name;

  /// How long the hold takes.
  final Duration fillTime;

  /// How far the hold had already run when the bar appeared.
  final Duration elapsed;

  /// The bar's height.
  static const double height = 120;

  @override
  State<ClearingBar> createState() => _ClearingBarState();
}

class _ClearingBarState extends State<ClearingBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fill = AnimationController(
    vsync: this,
    duration: widget.fillTime,
    value: widget.fillTime == Duration.zero
        ? 1
        : widget.elapsed.inMicroseconds / widget.fillTime.inMicroseconds,
  )..forward();

  @override
  void dispose() {
    _fill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    height: ClearingBar.height,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    decoration: BoxDecoration(
      color: context.stagePalette.cueCard,
      border: Border(
        top: BorderSide(color: context.stagePalette.ink, width: 2),
      ),
    ),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        AppText(
          context.l10n.stageTrackClearing(widget.name),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: context.stagePalette.ink,
            fontSize: 26,
            fontWeight: FontWeight.w800,
            height: 1.2,
          ),
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 12,
            child: ColoredBox(
              color: context.stagePalette.clearTrack,
              child: AnimatedBuilder(
                animation: _fill,
                builder: (context, _) => Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: _fill.value,
                    heightFactor: 1,
                    child: ColoredBox(color: context.stagePalette.ink),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
