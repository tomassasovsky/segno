import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/loop_settings/loop_track_names.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/theme/theme.dart';

/// The Loop mode page: the five mode cards with their diagrams (the pen's
/// `mode-choices`, 420 high, under the tabs), and under them the panel of
/// the card the player picked.
///
/// A card the engine refuses right now is dimmed and locked: it keeps its
/// description, says why under it, and offers "See how". Picking it opens
/// the panel, which names the cause (the tracks whose lengths do not fit,
/// the take, or the queued action) and offers to keep the current mode or
/// to run the one action that clears the cause and switch. A mode that only
/// has to stop playing loops asks that in the same panel. After a switch
/// one line says what was done.
class LoopModePage extends StatefulWidget {
  /// Creates a [LoopModePage].
  const new({super.key});

  @override
  State<LoopModePage> createState() => _LoopModePageState();

  /// What the gate reads off a projection: whether the audio device is open
  /// (with it closed every change applies as posted), the count-in, the
  /// mode and the primary track, and every track's state, queued trigger,
  /// in-flight layer and length. A change in any of them can open or close a
  /// card.
  static int _gateSignature(LooperState state) => Object.hashAll([
    state.transport.deviceRunning,
    state.transport.countingIn,
    state.transport.looperMode,
    state.transport.primaryTrack,
    for (final track in state.tracks) ...[
      track.state,
      track.pending,
      track.pendingTrigger,
      track.layerInFlight,
      track.lengthFrames,
    ],
  ]);

  /// The card's line under its description while the engine refuses it.
  static String? _reason(
    AppLocalizations l10n,
    LooperMode mode,
    LooperModeGate gate,
    int primary,
  ) => switch (gate) {
    LooperModeGate.open || LooperModeGate.playing => null,
    LooperModeGate.capturing => l10n.loopModeReasonCapturing,
    LooperModeGate.queued => l10n.loopModeReasonQueued,
    LooperModeGate.spans => switch (mode) {
      LooperMode.multi => l10n.loopModeReasonEqualLengths,
      _ => l10n.loopModeReasonFollowPrimary(primary < 0 ? 1 : primary + 1),
    },
  };

  static String _description(AppLocalizations l10n, LooperMode mode) =>
      switch (mode) {
        LooperMode.multi => l10n.loopModeMultiDesc,
        LooperMode.sync => l10n.loopModeSyncDesc,
        LooperMode.song => l10n.loopModeSongDesc,
        LooperMode.band => l10n.loopModeBandDesc,
        LooperMode.free => l10n.loopModeFreeDesc,
      };
}

class _LoopModePageState extends State<LoopModePage> {
  /// Kept so [dispose] can drop a held switch after `context` is unsafe.
  late final RecordOptionsCubit _record = context.read<RecordOptionsCubit>();

  @override
  void initState() {
    super.initState();
    _record
      ..dismissLooperModeChoice()
      ..measureLooperModes();
  }

  @override
  void dispose() {
    // A switch waiting for a take to end is the page's question: it does
    // not land after the player has left.
    _record.dismissLooperModeChoice();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final blocks = context
        .select<RecordOptionsCubit, Map<LooperMode, LooperModeBlock>>(
          (cubit) => cubit.state.looperModeBlocks,
        );
    final choice = context.select<RecordOptionsCubit, LooperModeChoice?>(
      (cubit) => cubit.state.modeChoice,
    );
    final switched = context.select<RecordOptionsCubit, LooperModeSwitched?>(
      (cubit) => cubit.state.modeSwitched,
    );
    final l10n = context.l10n;
    final primary = context.select<LooperBloc, int>(
      (bloc) => bloc.state.transport.primaryTrack,
    );
    // The cards share the content width (#1590), under the tabs where every
    // Loop settings tab starts (#1672).
    return Positioned(
      left: 0,
      right: 0,
      top: kLoopTabContentTop,
      // The reasons change when a take starts or ends, a queued action lands,
      // a length moves or the mode or the primary track changes, so the
      // gates are measured again on the state the gate reads. A switch the
      // panel holds for a take's end goes through on the same measure.
      child: BlocListener<LooperBloc, LooperState>(
        listenWhen: (before, after) =>
            LoopModePage._gateSignature(before) !=
            LoopModePage._gateSignature(after),
        listener: (context, _) =>
            context.read<RecordOptionsCubit>().measureLooperModes(),
        child: LooperModeRequests(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  for (final (i, mode) in LooperMode.values.indexed) ...[
                    if (i > 0) const SizedBox(width: 24),
                    Expanded(
                      child: _ModeCard(
                        key: Key('loop_mode_${mode.name}'),
                        mode: mode,
                        selected: mode == current,
                        picked: mode == choice?.mode,
                        description: LoopModePage._description(l10n, mode),
                        reason: mode == current
                            ? null
                            : LoopModePage._reason(
                                l10n,
                                mode,
                                blocks[mode]?.gate ?? LooperModeGate.open,
                                primary,
                              ),
                        onTap: () {
                          if (mode != current) {
                            context.read<RecordOptionsCubit>().chooseLooperMode(
                              mode,
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 24),
              if (choice != null && choice.mode != current)
                _ModePanel(
                  mode: choice.mode,
                  current: current,
                  block:
                      choice.resolving ??
                      blocks[choice.mode] ??
                      const LooperModeBlock(LooperModeGate.open),
                  resolving: choice.resolving != null,
                )
              else if (switched != null && switched.mode == current)
                _ModeResultLine(switched: switched),
            ],
          ),
        ),
      ),
    );
  }
}

/// One mode card: 420 high, the name with a check when selected or a lock
/// when refused, the three-track diagram, the description, and for a
/// refused mode the reason under it and "See how".
class _ModeCard extends StatelessWidget {
  const new({
    required this.mode,
    required this.selected,
    required this.picked,
    required this.description,
    required this.reason,
    required this.onTap,
    super.key,
  });

  final LooperMode mode;
  final bool selected;

  /// Whether the panel under the cards is this card's.
  final bool picked;
  final String description;

  /// Why the engine refuses the mode right now, or `null`.
  final String? reason;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final name = looperModeLabels(l10n)[mode]!.label;
    final reason = this.reason;
    final blocked = reason != null;
    return Semantics(
      button: true,
      selected: selected,
      label: name,
      value: blocked ? '$description $reason' : description,
      hint: blocked ? l10n.loopModeSeeHow : null,
      child: LoopFocusable(
        onActivate: onTap,
        child: Material(
          color: selected ? surface.accentSurface : surface.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: selected
                  ? surface.accent
                  : picked
                  ? surface.textPrimary
                  : surface.borderSubtle,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: SizedBox(
              height: 420,
              child: Stack(
                children: [
                  Positioned(
                    left: 29,
                    top: 29,
                    child: AppText(
                      name,
                      style: TextStyle(
                        color: blocked
                            ? surface.textSecondary
                            : surface.textPrimary,
                        fontSize: 36,
                        height: 1,
                      ),
                    ),
                  ),
                  if (selected)
                    Positioned(
                      right: 29,
                      top: 37,
                      child: Icon(
                        LucideIcons.check,
                        size: 28,
                        color: surface.textPrimary,
                      ),
                    ),
                  if (blocked)
                    Positioned(
                      right: 29,
                      top: 37,
                      child: Icon(
                        LucideIcons.lock,
                        key: Key('loop_mode_${mode.name}_lock'),
                        size: 28,
                        color: surface.textSecondary,
                        semanticLabel: l10n.loopModeBlockedSemantics,
                      ),
                    ),
                  // Centred: the card is the row's share, wider than the
                  // pen's 330.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 100,
                    child: Center(
                      child: Opacity(
                        opacity: blocked ? 0.35 : 1,
                        child: _ModeDiagram(mode: mode, selected: selected),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 29,
                    top: 262,
                    right: 29,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          description,
                          key: Key('loop_mode_${mode.name}_description'),
                          maxLines: 2,
                          style: TextStyle(
                            color: surface.textSecondary,
                            fontSize: 24,
                            height: 34 / 24,
                          ),
                        ),
                        if (blocked) ...[
                          const SizedBox(height: 6),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: AppText(
                              reason,
                              key: Key('loop_mode_${mode.name}_reason'),
                              maxLines: 1,
                              style: TextStyle(
                                color: surface.textPrimary,
                                fontSize: 22,
                                height: 30 / 22,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (blocked)
                    Positioned(
                      left: 29,
                      bottom: 20,
                      child: Row(
                        key: Key('loop_mode_${mode.name}_how'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppText(
                            l10n.loopModeSeeHow,
                            style: TextStyle(
                              color: surface.accentAlt,
                              fontSize: 21,
                              height: 1,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            LucideIcons.chevronRight,
                            size: 20,
                            color: surface.accentAlt,
                          ),
                        ],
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

/// What the panel reads of one track: its state, its length and what an
/// armed action on it waits for.
final class _TrackFact extends Equatable {
  const new({
    required this.channel,
    required this.state,
    required this.lengthFrames,
    required this.bars,
    required this.seconds,
    required this.trigger,
  });

  final int channel;
  final TrackState state;
  final int lengthFrames;

  /// The length in whole bars, or `null` when it is not a whole number.
  final int? bars;
  final double seconds;
  final ArmTrigger? trigger;

  @override
  List<Object?> get props => [
    channel,
    state,
    lengthFrames,
    bars,
    seconds,
    trigger,
  ];
}

/// Every track's [_TrackFact], compared by value so the panel is rebuilt
/// only when one of them changes.
final class _TrackFacts extends Equatable {
  const new(this.tracks);

  /// Reads [state]'s tracks.
  factory fromState(LooperState state) {
    final sampleRate = state.status.sampleRate;
    return _TrackFacts([
      for (final track in state.tracks)
        _TrackFact(
          channel: track.channel,
          state: track.state,
          lengthFrames: track.lengthFrames,
          bars: track.wholeBars(
            transport: state.transport,
            sampleRate: sampleRate,
          ),
          seconds: sampleRate > 0 ? track.lengthFrames / sampleRate : 0,
          trigger: track.pendingTrigger,
        ),
    ]);
  }

  final List<_TrackFact> tracks;

  /// Whether a loop is playing: the switch stops it.
  bool get anyPlaying => tracks.any(
    (track) =>
        track.lengthFrames > 0 &&
        (track.state == TrackState.playing ||
            track.state == TrackState.overdubbing),
  );

  _TrackFact? of(int channel) {
    for (final track in tracks) {
      if (track.channel == channel) return track;
    }
    return null;
  }

  @override
  List<Object?> get props => [tracks];
}

/// The panel's words for one block.
typedef _PanelCopy = ({
  String title,
  String body,
  String keep,
  String fix,
  String? busy,
});

/// The name of the track on [channel], or its number when [names] is
/// shorter than the rig.
String _trackName(List<String> names, int channel) =>
    channel < names.length ? names[channel] : '${channel + 1}';

/// [channels]' names as one phrase: "Track 3", "Track 3 and Track 4",
/// "Track 1, Track 3 and Track 4".
String _trackList(
  AppLocalizations l10n,
  List<String> names,
  List<int> channels,
) {
  final all = [for (final channel in channels) _trackName(names, channel)];
  if (all.length < 2) return all.join();
  return l10n.loopModeTrackList(
    all.sublist(0, all.length - 1).join(', '),
    all.last,
  );
}

_PanelCopy _panelCopy(
  AppLocalizations l10n, {
  required LooperMode mode,
  required LooperMode current,
  required LooperModeBlock block,
  required _TrackFacts facts,
  required List<String> names,
}) {
  final labels = looperModeLabels(l10n);
  final to = labels[mode]!.label;
  final from = labels[current]!.label;
  final tracks = _trackList(l10n, names, block.channels);
  final count = block.channels.length;
  switch (block.gate) {
    case LooperModeGate.spans:
      return (
        title: l10n.loopModeLengthsTitle(to),
        body: [
          l10n.loopModeLengthsBody(count, tracks, to),
          // Song and Free take back any length. The other modes may not:
          // clearing the timing track leaves the rest to another one, which
          // the cleared take need not fit.
          switch (current) {
            LooperMode.song ||
            LooperMode.free => l10n.loopModeLengthsUndo(count, from),
            LooperMode.multi ||
            LooperMode.sync ||
            LooperMode.band => l10n.loopModeLengthsUndoInFree(count),
          },
          if (facts.anyPlaying) l10n.loopModeStopsLoops,
        ].join(' '),
        keep: l10n.loopModeKeepMode(from),
        // Past two names the button would not hold them: it counts instead,
        // and the panel's sentence and rows still name each track.
        fix: count > 2
            ? l10n.loopModeLengthsFixMany(count)
            : l10n.loopModeLengthsFix(tracks),
        busy: null,
      );
    case LooperModeGate.capturing when block.channels.isEmpty:
      return (
        title: l10n.loopModeCountInTitle,
        body: l10n.loopModeCountInBody(to),
        keep: l10n.consoleKeepIt,
        fix: l10n.loopModeCountInFix(to),
        busy: l10n.loopModeQueuedCancelling,
      );
    case LooperModeGate.capturing:
      final recording = block.channels.any(
        (channel) => facts.of(channel)?.state == TrackState.recording,
      );
      return (
        title: recording
            ? l10n.loopModeRecordingTitle(count, tracks)
            : l10n.loopModeOverdubbingTitle(count, tracks),
        body: l10n.loopModeTakeBody(to),
        keep: l10n.loopModeTakeKeep,
        fix: l10n.loopModeTakeFix(to),
        busy: l10n.loopModeTakeFinishing,
      );
    case LooperModeGate.queued:
      return (
        title: count == 0
            ? l10n.loopModeReasonQueued
            : l10n.loopModeQueuedTitle(count, tracks),
        body: [
          l10n.loopModeQueuedBody(to),
          if (facts.anyPlaying) l10n.loopModeStopsLoops,
        ].join(' '),
        keep: l10n.consoleKeepIt,
        fix: l10n.loopModeQueuedFix(count == 0 ? 1 : count, to),
        busy: l10n.loopModeQueuedCancelling,
      );
    case LooperModeGate.playing:
      return (
        title: l10n.modeChangeStopTitle(to),
        body: l10n.modeChangeStopBody,
        keep: l10n.consoleKeepIt,
        fix: l10n.modeChangeStopConfirm,
        busy: null,
      );
    case LooperModeGate.open:
      return (
        title: l10n.modeChangeStopTitle(to),
        body: '',
        keep: l10n.consoleKeepIt,
        fix: l10n.loopModeSwitchTo(to),
        busy: null,
      );
  }
}

/// The panel under the cards for the picked [mode]: the cause on the left,
/// the tracks behind it in the middle, and Keep over the one action on the
/// right. While [resolving], the action has run and its switch waits for
/// the engine: the action is disabled and says what it waits for.
class _ModePanel extends StatelessWidget {
  const new({
    required this.mode,
    required this.current,
    required this.block,
    required this.resolving,
  });

  final LooperMode mode;
  final LooperMode current;
  final LooperModeBlock block;
  final bool resolving;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final facts = context.select<LooperBloc, _TrackFacts>(
      (bloc) => _TrackFacts.fromState(bloc.state),
    );
    final names = trackDisplayNames(context, facts.tracks.length);
    final copy = _panelCopy(
      l10n,
      mode: mode,
      current: current,
      block: block,
      facts: facts,
      names: names,
    );
    final record = context.read<RecordOptionsCubit>();
    return Semantics(
      container: true,
      liveRegion: true,
      label: copy.title,
      child: Container(
        key: const Key('loop_mode_panel'),
        constraints: const BoxConstraints(minHeight: 300),
        padding: const EdgeInsets.symmetric(horizontal: 44, vertical: 40),
        decoration: BoxDecoration(
          color: surface.cardHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: surface.borderStrong),
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 560,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      copy.title,
                      key: const Key('loop_mode_panel_title'),
                      style: TextStyle(
                        color: surface.textPrimary,
                        fontSize: 32,
                        height: 1.2,
                      ),
                    ),
                    if (copy.body.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      AppText(
                        copy.body,
                        key: const Key('loop_mode_panel_body'),
                        style: TextStyle(
                          color: surface.textSecondary,
                          fontSize: 23,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 56),
              Expanded(
                child: switch (block.gate) {
                  LooperModeGate.spans => _LengthRows(
                    facts: facts,
                    names: names,
                    clears: block.channels,
                  ),
                  LooperModeGate.capturing ||
                  LooperModeGate.queued => _TrackChips(
                    facts: facts,
                    names: names,
                    channels: block.channels,
                    capturing: block.gate == LooperModeGate.capturing,
                  ),
                  LooperModeGate.open ||
                  LooperModeGate.playing => const SizedBox.shrink(),
                },
              ),
              const SizedBox(width: 56),
              SizedBox(
                width: 480,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LoopOutlinedButton(
                      key: const Key('loop_mode_panel_keep'),
                      width: 480,
                      radius: 9,
                      fitLabel: true,
                      // Once the action has run there is no take or arm
                      // left to keep: what Keep still decides is the mode.
                      label: resolving
                          ? l10n.loopModeKeepMode(
                              looperModeLabels(l10n)[current]!.label,
                            )
                          : copy.keep,
                      onTap: record.dismissLooperModeChoice,
                    ),
                    const SizedBox(height: 15),
                    LoopOutlinedButton(
                      key: const Key('loop_mode_panel_fix'),
                      width: 480,
                      radius: 9,
                      fitLabel: true,
                      // Waiting, it is a status and not an action: it loses
                      // the accent fill.
                      tone: resolving
                          ? LoopButtonTone.raised
                          : LoopButtonTone.accent,
                      label: resolving ? copy.busy ?? copy.fix : copy.fix,
                      onTap: resolving ? null : record.resolveLooperMode,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row per recorded track: its name, a bar as long as its share of the
/// longest track, and its length. The tracks the action clears are drawn
/// as outlines.
class _LengthRows extends StatelessWidget {
  const new({required this.facts, required this.names, required this.clears});

  final _TrackFacts facts;
  final List<String> names;
  final List<int> clears;

  @override
  Widget build(BuildContext context) {
    final recorded = [
      for (final track in facts.tracks)
        if (track.lengthFrames > 0) track,
    ];
    final longest = recorded.fold<int>(
      1,
      (longest, track) =>
          track.lengthFrames > longest ? track.lengthFrames : longest,
    );
    // Eight recorded tracks still fit the panel: past four the rows are
    // shorter and closer.
    final compact = recorded.length > 4;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final (i, track) in recorded.indexed) ...[
          if (i > 0) SizedBox(height: compact ? 8 : 14),
          _LengthRow(
            key: Key('loop_mode_length_${track.channel}'),
            name: _trackName(names, track.channel),
            fraction: track.lengthFrames / longest,
            bars: track.bars,
            seconds: track.seconds,
            clears: clears.contains(track.channel),
            height: compact ? 24 : 40,
          ),
        ],
      ],
    );
  }
}

class _LengthRow extends StatelessWidget {
  const new({
    required this.name,
    required this.fraction,
    required this.bars,
    required this.seconds,
    required this.clears,
    required this.height,
    super.key,
  });

  final String name;
  final double fraction;
  final int? bars;
  final double seconds;
  final bool clears;
  final double height;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final bars = this.bars;
    final length = bars != null
        ? l10n.stageBarsFigure(bars)
        : seconds > 0
        ? l10n.loopModeLengthSeconds(seconds.toStringAsFixed(1))
        : '';
    final text = TextStyle(
      color: clears ? surface.textPrimary : surface.textSecondary,
      fontSize: height < 40 ? 20 : 22,
      height: 1,
    );
    return Semantics(
      label: name,
      value: clears ? '$length, ${l10n.loopModeLengthClears}' : length,
      excludeSemantics: true,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            SizedBox(
              width: 150,
              child: AppText(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text,
              ),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: fraction.clamp(0.02, 1).toDouble(),
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: clears ? null : surface.controlStrong,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: clears
                            ? surface.textPrimary
                            : surface.borderStrong,
                        width: clears ? 2 : 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 20),
            SizedBox(
              width: 160,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerEnd,
                child: AppText(length, maxLines: 1, style: text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A chip per track behind a take or a queued action: a dot, the track and
/// what it is doing or waiting for.
class _TrackChips extends StatelessWidget {
  const new({
    required this.facts,
    required this.names,
    required this.channels,
    required this.capturing,
  });

  final _TrackFacts facts;
  final List<String> names;
  final List<int> channels;

  /// Whether the chips are takes (else queued actions).
  final bool capturing;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, channel) in channels.indexed) ...[
          if (i > 0) const SizedBox(height: 14),
          _TrackChip(
            key: Key('loop_mode_chip_$channel'),
            dot: capturing ? surface.rec : surface.textPrimary,
            label: _label(l10n, _trackName(names, channel), facts.of(channel)),
          ),
        ],
      ],
    );
  }

  String _label(AppLocalizations l10n, String name, _TrackFact? track) {
    if (capturing) {
      return track?.state == TrackState.recording
          ? l10n.loopModeChipRecording(name)
          : l10n.loopModeChipOverdubbing(name);
    }
    return switch (track?.trigger) {
      ArmTrigger.grid => l10n.loopModeChipGrid(name),
      ArmTrigger.sound => l10n.loopModeChipSound(name),
      ArmTrigger.handoff => l10n.loopModeChipHandoff(name),
      null => name,
    };
  }
}

class _TrackChip extends StatelessWidget {
  const new({required this.dot, required this.label, super.key});

  final Color dot;
  final String label;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: surface.borderStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: AppText(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: surface.textPrimary,
                fontSize: 24,
                height: 1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The one line after a switch: what was done for it.
class _ModeResultLine extends StatelessWidget {
  const new({required this.switched});

  final LooperModeSwitched switched;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final block = switched.block;
    final count = context.select<LooperBloc, int>(
      (bloc) => bloc.state.tracks.length,
    );
    final tracks = _trackList(
      l10n,
      trackDisplayNames(context, count),
      block.channels,
    );
    final mode = looperModeLabels(l10n)[switched.mode]!.label;
    final said = switch (block.gate) {
      LooperModeGate.open => l10n.loopModeSwitched(mode),
      LooperModeGate.playing => l10n.loopModeSwitchedStopped(mode),
      LooperModeGate.spans => l10n.loopModeSwitchedCleared(
        block.channels.length,
        mode,
        tracks,
      ),
      LooperModeGate.capturing when block.channels.isEmpty =>
        l10n.loopModeSwitchedCountIn(mode),
      LooperModeGate.capturing => l10n.loopModeSwitchedTake(tracks, mode),
      LooperModeGate.queued when block.channels.isEmpty =>
        l10n.loopModeSwitched(mode),
      LooperModeGate.queued => l10n.loopModeSwitchedQueued(tracks, mode),
    };
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          children: [
            Icon(LucideIcons.check, size: 28, color: surface.success),
            const SizedBox(width: 14),
            Expanded(
              child: AppText(
                said,
                key: const Key('loop_mode_result'),
                style: TextStyle(
                  color: surface.textPrimary,
                  fontSize: 26,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The pen's three-track diagram for a mode: each track is a 272 x 32 row of
/// loop blocks, drawn from the pen's own block positions.
class _ModeDiagram extends StatelessWidget {
  const new({required this.mode, required this.selected});

  final LooperMode mode;
  final bool selected;

  /// Each track's blocks as (left, width) in the 272-wide row.
  static const Map<LooperMode, List<List<(double, double)>>> _blocks = {
    LooperMode.multi: [
      [(0, 272)],
      [(0, 272)],
      [(0, 272)],
    ],
    LooperMode.sync: [
      [(0, 60), (71, 60), (141, 60), (212, 60)],
      [(0, 131), (141, 131)],
      [(0, 272)],
    ],
    LooperMode.song: [
      [(0, 82)],
      [(95, 82)],
      [(190, 82)],
    ],
    LooperMode.band: [
      [(0, 272)],
      [(0, 131)],
      [(141, 131)],
    ],
    LooperMode.free: [
      [(0, 101), (114, 101)],
      [(41, 166)],
      [(8, 66), (90, 66), (171, 66)],
    ],
  };

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final fill = selected ? surface.accentAlt : surface.controlStrong;
    final edge = selected ? surface.textPrimary : surface.borderStrong;
    return SizedBox(
      width: 272,
      height: 140,
      child: Stack(
        children: [
          for (final (row, blocks) in _blocks[mode]!.indexed)
            for (final (left, width) in blocks)
              Positioned(
                left: left,
                top: 6 + 48.0 * row,
                child: Container(
                  width: width,
                  height: 32,
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: edge),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
