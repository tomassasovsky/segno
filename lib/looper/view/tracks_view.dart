import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/edit_panel/stage_edit_layer.dart';
import 'package:segno/looper/view/foot_backing_view.dart';
import 'package:segno/looper/view/foot_bounce_view.dart';
import 'package:segno/looper/view/foot_custom_view.dart';
import 'package:segno/looper/view/foot_length_view.dart';
import 'package:segno/looper/view/foot_mode_view.dart';
import 'package:segno/looper/view/foot_peel_view.dart';
import 'package:segno/looper/view/foot_quantize_view.dart'
    show footQuantizeRefusalText;
import 'package:segno/looper/view/foot_tempo_view.dart'
    show footTempoRefusalText;
import 'package:segno/looper/view/foot_transpose_view.dart'
    show footTransposeRefusalText;
import 'package:segno/looper/view/stage_lock_layer.dart';
import 'package:segno/looper/view/stage_menu.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/looper/view/tracks_commands.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/tuner/view/foot_tuner_view.dart';
import 'package:settings_repository/settings_repository.dart' show TrackView;

/// The main display's stage (SEG-227): the band, then the active bank's four
/// track columns, drawn as Setup › Appearance's track view says (Meters,
/// Rings or Waves). The smaller display follows the selected track on its
/// own.
///
/// The chrome ([StageTopBar], [StageMenuLayer], [StageLockLayer]) and each
/// [TrackColumn] are their own widgets; the tracks keyboard
/// map and the shared dispatch/announce helpers live in [TracksCommands]. This
/// view is just the layout that wires them together.
class TracksView extends StatefulWidget {
  /// Creates a [TracksView].
  const new({super.key});

  /// The stage's margin at each side (`LOOK AND FEEL / Tokens`).
  static const double margin = 24;

  /// The gap between columns, and above and below them.
  static const double gap = 16;

  @override
  State<TracksView> createState() => _TracksViewState();
}

class _TracksViewState extends State<TracksView> {
  /// The message after Clear all, whose Undo restores the whole rig. Undo
  /// routes through the shared [TracksCommands.undoClearAll], so the message,
  /// `⌘⇧C` and the pedal can never drift; the message is the discoverable
  /// moment, the key and the pedal the permanent ways. `StandingNotices`
  /// ends it once the clear can no longer be undone, whatever undid it.
  void _showUndoClearAll() {
    if (!mounted) return;
    final notices = context.read<NoticesCubit>();
    final bloc = context.read<LooperBloc>();
    final control = context.read<ControlCubit>();
    notices.show(
      Notice(
        id: AppNoticeId.undoClearAll,
        title: (l10n) => l10n.undoClearAllToast,
        action: NoticeAction(
          id: AppNoticeId.undoClearAllAction,
          icon: NoticeIcon.undo,
          label: (l10n) => l10n.undoClearAllAction,
          onPressed: () {
            // The message is in every screen's top bar, so Undo works with
            // the stage gone too: straight to the rig, unannounced.
            if (mounted) {
              TracksCommands(context).undoClearAll();
            } else if (bloc.state.tracks.any((track) => track.clearRestore)) {
              control.undoClearAll();
            }
            notices.clear(AppNoticeId.undoClearAll);
          },
        ),
      ),
    );
  }

  /// A press in a performance view that changed nothing: a warning that
  /// says why and goes by itself.
  void _refused(String id, NoticeText title, {NoticeText? body}) => context
      .read<NoticesCubit>()
      .show(Notice(id: id, tone: NoticeTone.warning, title: title, body: body));

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => StageLockCubit(),
      child: _TracksBody(
        onRefused: _refused,
        onUndoClearAll: _showUndoClearAll,
      ),
    );
  }
}

class _TracksBody extends StatelessWidget {
  const new({required this.onRefused, required this.onUndoClearAll});

  final void Function(String id, NoticeText title, {NoticeText? body})
  onRefused;
  final void Function() onUndoClearAll;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tracksState = context.watch<TracksCubit>().state;
    // Mode / cursor / bank are the shared control overlay — the single owner
    // every surface (keyboard, tiles, pedal) reads and writes.
    final overlay = context.watch<ControlCubit>().state;
    final mode = overlay.mode;
    // NOT `context.watch<LooperBloc>()`: any change to one track would
    // rebuild this whole method: the theme, the listeners, the Scaffold and
    // all eight columns.
    // Measured at 10.98ms p50 in the build phase on the Pi against a 16.7ms
    // frame (#638). This selector holds only values a moving meter cannot
    // change, so a level tick no longer reaches the chrome; the per-track
    // data is subscribed one level down, in [_TrackSlot], and the moving
    // level one level below THAT, in [TrackPeakMeter].
    final chrome = context.select<LooperBloc, _ChromeState>(
      (bloc) => _ChromeState.of(bloc.state),
    );
    // How the columns draw their loops: Setup › Appearance › Track view.
    final view = context.select<AppearanceCubit, TrackView>(
      (cubit) => cubit.state.trackView,
    );

    final bankTracks = [
      for (final channel in chrome.channels)
        if (overlay.bankContains(channel)) channel,
    ];
    int? barsOf(int channel) => chrome.bars[channel];
    int? beatsOf(int channel) => chrome.beats[channel];

    // Settings are reachable from the top bar's gear, and on the desktop by
    // right-clicking anywhere or pressing `S` (and from the macOS menu bar).
    return MultiBlocListener(
      listeners: [
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (before, after) =>
              before.footMixerFailure != after.footMixerFailure &&
              after.mode == InteractionMode.mixer,
          listener: (_, _) => onRefused(
            AppNoticeId.footMixerFailure,
            (l10n) => l10n.footMixerFailure,
          ),
        ),
        BlocListener<ControlCubit, ControlState>(
          // The Fade surface and an assigned Fade in any mode.
          listenWhen: (before, after) =>
              before.footFadeFailure != after.footFadeFailure,
          listener: (_, state) {
            final empty = state.footFadeRefusedEmpty;
            onRefused(
              AppNoticeId.footFadeFailure,
              (l10n) => empty > 0
                  ? l10n.footFadeRefusedEmpty(empty)
                  : l10n.footFadeFailure,
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // A refused FX-mode stomp says why: the bound effect is gone, or
          // the rig refused the write (#1229). So does a MIDI or external
          // toggle, in any mode.
          listenWhen: (before, after) =>
              before.footFxFailure != after.footFxFailure,
          listener: (_, state) {
            final refusal = state.footFxRefusal;
            onRefused(
              AppNoticeId.footFxFailure,
              (l10n) => switch (refusal) {
                FootFxRefusal.unavailable => l10n.footFxUnavailable,
                FootFxRefusal.noRoom => l10n.fxNoRoomToTurnOn,
                FootFxRefusal.failed => l10n.footFxFailure,
              },
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // The Reverse surface and an assigned Reverse in any mode.
          listenWhen: (before, after) =>
              before.footReverseFailure != after.footReverseFailure,
          listener: (_, state) {
            final empty = state.footReverseRefusedEmpty;
            onRefused(
              AppNoticeId.footReverseFailure,
              (l10n) => empty > 0
                  ? l10n.footReverseRefusedEmpty(empty)
                  : l10n.footReverseFailure,
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // The Speed surface and an assigned Speed in any mode.
          listenWhen: (before, after) =>
              before.footSpeedFailure != after.footSpeedFailure,
          listener: (_, state) {
            final empty = state.footSpeedRefusedEmpty;
            onRefused(
              AppNoticeId.footSpeedFailure,
              (l10n) =>
                  empty ? l10n.footSpeedRefusedEmpty : l10n.footSpeedFailure,
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // The Transpose surface and an assigned Transpose in any mode.
          listenWhen: (before, after) =>
              before.footTransposeFailure != after.footTransposeFailure,
          listener: (_, state) {
            final refusal = state.footTransposeRefusal;
            onRefused(
              AppNoticeId.footTransposeRefused,
              (l10n) => footTransposeRefusalText(l10n, refusal),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // A Quantize press that changed nothing says why.
          listenWhen: (before, after) =>
              before.footQuantizeFailure != after.footQuantizeFailure,
          listener: (_, state) {
            final refusal = state.footQuantizeRefusal;
            onRefused(
              AppNoticeId.footQuantizeRefused,
              (l10n) => footQuantizeRefusalText(l10n, refusal),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // Every refused pedal of the Tempo surface says why.
          listenWhen: (before, after) =>
              before.footTempoFailure != after.footTempoFailure,
          listener: (_, state) {
            final text = footTempoRefusalText(
              state.footTempoRefusal,
              clearing: state.footTempoRefusedClear,
            );
            onRefused(
              state.footTempoRefusedClear
                  ? AppNoticeId.tempoClearRefused
                  : AppNoticeId.tempoRefused,
              text.title,
              body: text.body,
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (before, after) =>
              before.footBounceNotices != after.footBounceNotices,
          listener: (context, state) {
            final notice = state.footBounceNotice;
            final track = state.footBounceNoticeTrack;
            final names = context.read<TracksCubit>().state.names;
            if (notice == FootBounceNotice.landed) {
              context.read<NoticesCubit>().show(
                Notice(
                  id: AppNoticeId.footBounce,
                  tone: NoticeTone.success,
                  title: (l10n) =>
                      l10n.footBounceDone(l10n.trackName(names, track)),
                ),
              );
              return;
            }
            onRefused(
              AppNoticeId.footBounce,
              (l10n) => footBounceNoticeText(l10n, notice),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // A backing file that did not play, from the Backing face or an
          // assigned control.
          listenWhen: (before, after) =>
              before.footBackingFailures != after.footBackingFailures,
          listener: (_, state) {
            final failure = state.footBackingFailure!;
            onRefused(
              AppNoticeId.footBackingFailed,
              (l10n) => footBackingFailureText(l10n, failure),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // Every refused Peel says why, whether the press came from the
          // Peel surface or from an assigned Peel in another mode.
          listenWhen: (before, after) =>
              before.footPeelFailure != after.footPeelFailure,
          listener: (_, state) {
            final refusal = state.footPeelRefusal;
            onRefused(
              AppNoticeId.footPeelRefused,
              (l10n) => footPeelRefusalText(l10n, refusal),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (before, after) =>
              before.clearAllSessionRefusals != after.clearAllSessionRefusals,
          listener: (_, _) => onRefused(
            AppNoticeId.assignedActionRefused,
            (l10n) => l10n.operationBusy(GuardKind.sessionApply.name),
          ),
        ),
        BlocListener<ControlCubit, ControlState>(
          // Every other refused assignment (a Custom switch, a CTRL switch
          // or a MIDI control), from any mode: one cause, one notice.
          listenWhen: (before, after) =>
              before.assignedActionFailure != after.assignedActionFailure &&
              after.assignedActionRefusal != null,
          listener: (context, state) {
            final names = context.read<TracksCubit>().state.names;
            final action = state.assignedActionRefusal!;
            final instruments = state.rig.instrumentNames;
            onRefused(
              AppNoticeId.assignedActionRefused,
              (l10n) => assignedActionRefusedText(
                l10n,
                names,
                action,
                instruments: instruments,
              ),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // Every refused foot Tuner press says why (#1229).
          listenWhen: (before, after) =>
              before.footTunerFailure != after.footTunerFailure,
          listener: (_, state) {
            final refusal = state.footTunerRefusal;
            onRefused(
              AppNoticeId.footTunerRefused,
              (l10n) => footTunerRefusalText(l10n, refusal),
            );
          },
        ),
        BlocListener<ControlCubit, ControlState>(
          // Every Multiply / Divide that changed nothing says why, from the
          // surface or from an assigned action in any mode (#1168).
          listenWhen: (before, after) =>
              before.footLengthFailure != after.footLengthFailure,
          listener: (_, state) {
            final refusal = state.footLengthRefusal;
            onRefused(
              AppNoticeId.footLengthRefused,
              (l10n) => footLengthRefusalText(l10n, refusal),
            );
          },
        ),
        BlocListener<SessionCubit, SessionState>(
          // React to a settled action — a save or load that finished or
          // failed — never the transient `working` tick.
          listenWhen: (previous, current) =>
              current.status != previous.status &&
              (current.status == SessionStatus.success ||
                  current.status == SessionStatus.failure),
          listener: showSessionOutcome,
        ),
        BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
          // Fire once on entering `Completed`, where the band says the
          // take was saved (a rename afterwards re-emits `Completed` with a
          // different result, which says nothing new). Every refused arm
          // fires too: each one is a new idle state
          // (PerformanceRecorderIdle.refusal), so each press gets a toast.
          listenWhen: (previous, current) =>
              (current is PerformanceRecorderCompleted &&
                  previous is! PerformanceRecorderCompleted) ||
              (current is PerformanceRecorderIdle &&
                  (current.lowDiskBlocked ||
                      current.driveUnavailable ||
                      current.refusedBy != null ||
                      current.busyWith != null ||
                      current.takeFailed != null ||
                      current.notRecovered > 0)),
          listener: onPerformanceRecorderState,
        ),
        BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
          // A take that could not be saved is being saved again: what was
          // said of it may no longer be true. A failure says it again.
          listenWhen: (previous, current) =>
              previous is PerformanceRecorderIdle &&
              previous.takeFailed != null &&
              current is PerformanceRecorderFinalizing,
          listener: (context, _) =>
              context.read<NoticesCubit>().clear(AppNoticeId.performance),
        ),
        BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
          // Finalizing back to Armed is a stop that failed before the
          // engine stopped: the take goes on, and the player is told
          // (#1639).
          listenWhen: (previous, current) =>
              previous is PerformanceRecorderFinalizing &&
              current is PerformanceRecorderArmed,
          listener: (context, _) => context.read<NoticesCubit>().show(
            Notice(
              id: AppNoticeId.performance,
              tone: NoticeTone.warning,
              title: (l10n) => l10n.perfStopFailed,
            ),
          ),
        ),
        BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
          // A Capture press while the last take is still being saved or
          // rendered keeps that state's face and counts the press; each
          // one says why (#1633).
          listenWhen: (previous, current) => switch ((previous, current)) {
            (
              PerformanceRecorderFinalizing(refusal: final before),
              PerformanceRecorderFinalizing(refusal: final after),
            ) ||
            (
              PerformanceRecorderRendering(refusal: final before),
              PerformanceRecorderRendering(refusal: final after),
            ) => before != after,
            _ => false,
          },
          listener: onPerformanceArmRefusedWhileFinishing,
        ),
        BlocListener<ControlCubit, ControlState>(
          // Any surface that clears the rig — the pedal's CLEAR, the `C`
          // key, the chrome button — lands in `ControlCubit.clearAll`, which
          // bumps `clearAllPulse` when a cleared take can come back. Fire the
          // undo toast on that pulse; a clear with nothing to restore never
          // bumps it, so the toast stays silent for an empty-rig CLEAR.
          listenWhen: (previous, current) =>
              current.clearAllPulse != previous.clearAllPulse,
          listener: (_, _) => onUndoClearAll(),
        ),
      ],
      child: Builder(
        builder: (context) => Focus(
          autofocus: true,
          onKeyEvent: TracksCommands(context).handleKey,
          child: GestureDetector(
            key: const Key('tracks_settings_secondaryTap'),
            behavior: HitTestBehavior.translucent,
            onSecondaryTapUp: (_) => unawaited(openSegnoSettings()),
            child: Scaffold(
              body: SafeArea(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned.fill(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // The band holds the stage's messages and
                          // must-act conditions (#1562), so the run
                          // below never moves for them.
                          const StageTopBar(),
                          FootModeSwitch(
                            Padding(
                              // The boards' grid (`STAGE / Multi`):
                              // 24 off each edge, 16 above and below,
                              // four 456 px columns 16 apart on the
                              // 1920 px stage.
                              padding: const EdgeInsets.symmetric(
                                horizontal: TracksView.margin,
                                vertical: TracksView.gap,
                              ),
                              child: Row(
                                key: const Key('stage_track_run'),
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: TracksView.gap,
                                children: [
                                  // _TrackSlot supplies its own
                                  // Expanded, so a slot with no track
                                  // takes no flex and its siblings
                                  // widen.
                                  for (final channel in bankTracks)
                                    _TrackSlot(
                                      channel: channel,
                                      name: l10n.displayTrackName(
                                        tracksState.nameOf(channel),
                                        channel,
                                      ),
                                      selected: channel == overlay.cursor,
                                      mode: mode,
                                      view: view,
                                      bars: barsOf(channel),
                                      quantizeDiv: chrome.quantizeDiv,
                                      beats: beatsOf(channel),
                                      looperMode: chrome.looperMode,
                                      clearFill:
                                          overlay.trackClearHold.channel ==
                                              channel
                                          ? overlay.trackClearHold
                                          : null,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // The edit panel over the stage (SEG-233).
                    const StageEditLayer(),
                    // Over everything, so a locked stage takes no touch in
                    // any foot mode either (SEG-228).
                    const StageLockLayer(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The slice of [LooperState] that [TracksView]'s own chrome depends on.
///
/// Deliberately excludes each track's own facts, which the slots below
/// follow per channel: including them here would rebuild the whole console
/// for a change to one track (#646). Levels (#1301) and playheads (#1563) are
/// not in the looper state at all.
///
/// [channels] is every track's channel, not just the active bank's: the bank
/// filter lives on [ControlCubit], so filtering here would rebuild the chrome
/// whenever the bank changed for no benefit. It is compared element-wise, so a
/// fresh list of equal channels is still equal.
class _ChromeState extends Equatable {
  const new({
    required this.channels,
    required this.bars,
    required this.beats,
    required this.quantizeDiv,
    required this.looperMode,
  });

  factory of(LooperState state) {
    return _ChromeState(
      channels: [for (final track in state.tracks) track.channel],
      bars: [
        for (final track in state.tracks)
          track.wholeBars(
            transport: state.transport,
            sampleRate: state.status.sampleRate,
          ),
      ],
      // A loop with no whole bars still counts its beats (#1168).
      beats: [
        for (final track in state.tracks) _beatsWithoutBars(track, state),
      ],
      quantizeDiv: state.transport.quantizeDiv,
      looperMode: state.transport.looperMode,
    );
  }

  /// A track's whole beats when it has no whole bars, else null.
  static int? _beatsWithoutBars(Track track, LooperState state) {
    final transport = state.transport;
    final sampleRate = state.status.sampleRate;
    if (track.wholeBars(transport: transport, sampleRate: sampleRate) != null) {
      return null;
    }
    return track.wholeBeats(transport: transport, sampleRate: sampleRate);
  }

  final List<int> channels;
  final List<int?> bars;
  final List<int?> beats;
  final GridDivision quantizeDiv;
  final LooperMode looperMode;

  @override
  List<Object?> get props => [channels, bars, beats, quantizeDiv, looperMode];
}

/// One [TrackColumn], subscribed to nothing but its own [channel]'s [Track].
///
/// Selecting per channel means only track 0's column can follow track 0, where
/// watching [LooperBloc] in [TracksView] rebuilt all eight columns plus the
/// entire console around them on every tick (#646). The level and the
/// playhead are followed one level further down, in the [TrackPeakMeter] and
/// the playhead leaves, so their ticks redraw a bar instead of the column.
class _TrackSlot extends StatelessWidget {
  const new({
    required this.channel,
    required this.name,
    required this.selected,
    required this.mode,
    required this.view,
    required this.bars,
    required this.beats,
    required this.quantizeDiv,
    required this.looperMode,
    required this.clearFill,
  });

  final int channel;
  final String name;
  final bool selected;
  final InteractionMode mode;
  final TrackView view;
  final int? bars;

  /// The track's length in whole beats when its bars are not whole (a Divide
  /// of a sole loop, #1168), else null.
  final int? beats;
  final GridDivision quantizeDiv;
  final LooperMode looperMode;

  final TrackClearHold? clearFill;

  @override
  Widget build(BuildContext context) {
    final track = context.select<LooperBloc, Track?>(
      (bloc) => trackOf(bloc.state, channel),
    );
    // The Song section waiting for the playing one's lap edge (#1077): the
    // screen shows it with the queued cue, whatever started the request.
    final waiting = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.songWaitingSection == channel,
    );
    final parked = context.select<LooperBloc, bool>(
      (bloc) => isParked(bloc.state),
    );
    final section = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.isSection(channel),
    );
    final startsAtLoopTop = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.takeStartsAtLoopTop(channel),
    );
    final recDub = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.pressEndsInOverdub(channel),
    );
    // Defence only: `channels` is derived from the same `tracks` list, and any
    // change to it changes [_ChromeState], so the row rebuilds in the same
    // frame and this should be unreachable. A bare SizedBox rather than an
    // Expanded, so the surviving columns widen.
    if (track == null) return const SizedBox.shrink();
    return Expanded(
      child: TrackColumn(
        track: track,
        name: name,
        selected: selected,
        mode: mode,
        view: view,
        bars: bars,
        beats: beats,
        quantizeDiv: quantizeDiv,
        recDub: recDub,
        songQueued: waiting,
        startsAtLoopTop: startsAtLoopTop,
        pedalVerb: trackPedalVerb(
          context.l10n,
          track,
          mode: mode,
          looperMode: looperMode,
          section: section,
          queued: track.pending || waiting || track.waitsToStart,
          parked: parked,
        ),
        clearFill: clearFill,
      ),
    );
  }
}

/// What [track]'s pedal does next, in words (`Main`: a track pedal shows its
/// action on the column only when it is not select).
///
/// In Mute it is Mute or Unmute, the same words whether the loop plays or is
/// all stopped ([parked]), and Play on a loop that is stopped while others
/// run.
///
/// In Record, only a [section] of Song or Band has one: Record on an empty
/// section and Play next on a recorded one that waits its turn. Null
/// otherwise, a Band rhythm track included: its press selects it.
String? trackPedalVerb(
  AppLocalizations l10n,
  Track track, {
  required InteractionMode mode,
  required LooperMode looperMode,
  required bool section,
  required bool queued,
  bool parked = false,
}) {
  if (!mode.isPlateState || queued) return null;
  if (mode == InteractionMode.mute) {
    if (!track.hasContent || track.isCapturing) return null;
    // Song's Mute only mutes (#1323).
    if (looperMode != LooperMode.song &&
        !parked &&
        !track.muted &&
        !track.isRunning) {
      return section ? l10n.stagePedalPlayNext : l10n.stageQueuePlay;
    }
    return track.muted ? l10n.stagePedalUnmute : l10n.stagePedalMute;
  }
  if (!section) return null;
  return switch (track.state) {
    TrackState.empty => l10n.stagePedalRecord,
    TrackState.stopped => l10n.stagePedalPlayNext,
    TrackState.playing ||
    TrackState.recording ||
    TrackState.overdubbing => null,
  };
}
