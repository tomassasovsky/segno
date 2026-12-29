import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/looper/view/loop_settings/loop_track_names.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// What the gate reads off a projection: whether the audio device is open
/// (with it closed every change applies as posted), the count-in, the mode
/// and the primary track, the loop's beats, and every track's state, queued
/// trigger, in-flight layer and length. A change in any of them can open or
/// close a card.
int loopModeGateSignature(LooperState state) => Object.hashAll([
  state.transport.deviceRunning,
  state.transport.countingIn,
  state.transport.looperMode,
  state.transport.primaryTrack,
  state.transport.primaryDesignation,
  state.transport.loopBeats,
  for (final track in state.tracks) ...[
    track.state,
    track.pending,
    track.pendingTrigger,
    track.layerInFlight,
    track.lengthFrames,
  ],
]);

/// The Loop mode block (the SetupLoop board's first row): the five mode
/// cards, each with its picture, name and line.
///
/// A mode the engine refuses right now keeps its card, its picture dimmed
/// and the reason in place of its line. Picking it, or picking any mode
/// while loops play, asks in the Loop mode sheet ([LoopModeSheet]); a mode
/// nothing stands in the way of switches at once. After a switch one line at
/// the head's end says what was done.
class LoopModeBlock extends StatelessWidget {
  /// Creates a [LoopModeBlock].
  const new({this.autofocus = false, super.key});

  /// Whether the encoder starts on the current mode's card.
  final bool autofocus;

  /// The card's line while the engine refuses its mode.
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

  static String _line(AppLocalizations l10n, LooperMode mode) => switch (mode) {
    LooperMode.multi => l10n.setupLoopModeMulti,
    LooperMode.sync => l10n.setupLoopModeSync,
    LooperMode.song => l10n.setupLoopModeSong,
    LooperMode.band => l10n.setupLoopModeBand,
    LooperMode.free => l10n.setupLoopModeFree,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final primary = context.select<LooperBloc, int>(
      (bloc) => bloc.state.transport.primaryTrack,
    );
    final blocks = context
        .select<RecordOptionsCubit, Map<LooperMode, LooperModeBlock>>(
          (cubit) => cubit.state.looperModeBlocks,
        );
    final switched = context.select<RecordOptionsCubit, LooperModeSwitched?>(
      (cubit) => cubit.state.modeSwitched,
    );
    final labels = looperModeLabels(l10n);
    return SetupBlock(
      title: l10n.setupLoopModeTitle,
      headRight: switched != null && switched.mode == current
          ? _ModeResult(switched: switched)
          : null,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, mode) in LooperMode.values.indexed) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: _ModeCard(
                    key: Key('loop_mode_${mode.name}'),
                    mode: mode,
                    name: labels[mode]!.label,
                    line: _line(l10n, mode),
                    selected: mode == current,
                    autofocus: autofocus && mode == current,
                    reason: mode == current
                        ? null
                        : _reason(
                            l10n,
                            mode,
                            blocks[mode]?.gate ?? LooperModeGate.open,
                            primary,
                          ),
                    onTap: mode == current
                        // The current card takes the encoder and does
                        // nothing.
                        ? () {}
                        : () => context
                              .read<RecordOptionsCubit>()
                              .chooseLooperMode(mode),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// One mode card: the board's 150 high option with the mode's picture, its
/// name and line. A refused mode dims its picture and says why in its line.
class _ModeCard extends StatelessWidget {
  const new({
    required this.mode,
    required this.name,
    required this.line,
    required this.selected,
    required this.autofocus,
    required this.reason,
    required this.onTap,
    super.key,
  });

  final LooperMode mode;
  final String name;
  final String line;
  final bool selected;
  final bool autofocus;
  final String? reason;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reason = this.reason;
    return Semantics(
      value: reason == null ? line : '$line $reason',
      child: SetupOption(
        label: name,
        selected: selected,
        autofocus: autofocus,
        sub: reason ?? line,
        minHeight: 150,
        picture: Opacity(
          opacity: reason == null ? 1 : 0.35,
          child: LoopModePicture(mode: mode, selected: selected),
        ),
        onTap: onTap,
      ),
    );
  }
}

/// The board's three-row picture of a mode, 180 by 62: each track a row of
/// 14 high loop blocks, light sky on the chosen card.
class LoopModePicture extends StatelessWidget {
  /// Creates a [LoopModePicture].
  const new({required this.mode, required this.selected, super.key});

  /// The mode drawn.
  final LooperMode mode;

  /// Whether its card is the chosen one.
  final bool selected;

  /// Each row's blocks as (left, width), from the board's `mode_pic`.
  static const Map<LooperMode, List<List<(double, double)>>> _rows = {
    LooperMode.multi: [
      [(0, 180)],
      [(0, 180)],
      [(0, 180)],
    ],
    LooperMode.sync: [
      [(0, 40), (46, 40), (92, 40), (138, 42)],
      [(0, 86), (94, 86)],
      [(0, 180)],
    ],
    LooperMode.song: [
      [(0, 56)],
      [(62, 56)],
      [(124, 56)],
    ],
    LooperMode.band: [
      [(0, 180)],
      [(0, 86)],
      [(94, 86)],
    ],
    LooperMode.free: [
      [(0, 64), (74, 64)],
      [(20, 110)],
      [(6, 40), (56, 40), (106, 40)],
    ],
  };

  @override
  Widget build(BuildContext context) {
    final fill = selected
        ? context.setupPalette.loopModePicture
        : context.setupPalette.trackFill;
    return SizedBox(
      width: 180,
      height: 62,
      child: Stack(
        children: [
          for (final (row, blocks) in _rows[mode]!.indexed)
            for (final (left, width) in blocks)
              Positioned(
                left: left,
                top: 4 + 20.0 * row,
                width: width,
                height: 14,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

/// The line at the Loop mode head's end after a switch: what was done.
class _ModeResult extends StatelessWidget {
  const new({required this.switched});

  final LooperModeSwitched switched;

  @override
  Widget build(BuildContext context) {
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
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1400),
        child: SetupStatus(
          key: const Key('loop_mode_result'),
          label: said,
          ok: true,
        ),
      ),
    );
  }
}

/// What the sheet reads of one track: its state, its length and what an
/// armed action on it waits for.
final class _TrackFact extends Equatable {
  const new({
    required this.channel,
    required this.state,
    required this.runs,
    required this.lengthFrames,
    required this.bars,
    required this.seconds,
    required this.trigger,
  });

  final int channel;
  final TrackState state;

  /// Whether its loop plays, or will from the loop's next top.
  final bool runs;
  final int lengthFrames;

  /// The length in whole bars, or `null` when it is not a whole number.
  final int? bars;
  final double seconds;
  final ArmTrigger? trigger;

  @override
  List<Object?> get props => [
    channel,
    state,
    runs,
    lengthFrames,
    bars,
    seconds,
    trigger,
  ];
}

/// Every track's [_TrackFact], compared by value so the sheet is rebuilt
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
          runs: track.isRunning || track.waitsToStart,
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
  bool get anyPlaying =>
      tracks.any((track) => track.lengthFrames > 0 && track.runs);

  _TrackFact? of(int channel) {
    for (final track in tracks) {
      if (track.channel == channel) return track;
    }
    return null;
  }

  @override
  List<Object?> get props => [tracks];
}

/// The sheet's words for one block.
typedef _SheetCopy = ({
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

_SheetCopy _sheetCopy(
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
        // and the sheet's sentence and rows still name each track.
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

/// The Loop mode question, a Setup sheet over the page while a picked mode
/// cannot switch at once: the cause on the left, the tracks behind it on
/// the right, and Keep and the one action that clears the cause and
/// switches. While the action's switch waits for the engine the action
/// turns into a status and Keep names the mode it keeps.
///
/// It keeps one size for every cause and both languages: the words and the
/// tracks sit in a box sized for the longest of them, eight tracks
/// included.
class LoopModeSheet extends StatefulWidget {
  /// Creates a [LoopModeSheet].
  const new({super.key});

  /// The sheet's width.
  static const double width = 1500;

  /// The words' and tracks' box: four lines of words, or eight track rows.
  static const double bodyHeight = 272;

  @override
  State<LoopModeSheet> createState() => _LoopModeSheetState();
}

class _LoopModeSheetState extends State<LoopModeSheet> {
  /// The question last asked, kept while the sheet closes after the answer.
  LooperModeChoice? _shown;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final choice = _shown =
        context.select<RecordOptionsCubit, LooperModeChoice?>(
          (cubit) => cubit.state.modeChoice,
        ) ??
        _shown;
    final blocks = context
        .select<RecordOptionsCubit, Map<LooperMode, LooperModeBlock>>(
          (cubit) => cubit.state.looperModeBlocks,
        );
    final facts = context.select<LooperBloc, _TrackFacts>(
      (bloc) => _TrackFacts.fromState(bloc.state),
    );
    final names = trackDisplayNames(context, facts.tracks.length);
    if (choice == null) return const SizedBox.shrink();
    final block =
        choice.resolving ??
        blocks[choice.mode] ??
        const LooperModeBlock(LooperModeGate.open);
    final resolving = choice.resolving != null;
    final copy = _sheetCopy(
      l10n,
      mode: choice.mode,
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
      child: SetupSheet(
        key: const Key('loop_mode_panel'),
        width: LoopModeSheet.width,
        title: copy.title,
        actions: [
          SetupMorphButton(
            key: const Key('loop_mode_panel_keep'),
            // Once the action has run there is no take or arm left to keep:
            // what Keep still decides is the mode.
            label: resolving
                ? l10n.loopModeKeepMode(looperModeLabels(l10n)[current]!.label)
                : copy.keep,
            onTap: record.dismissLooperModeChoice,
          ),
          SetupMorphButton(
            key: const Key('loop_mode_panel_fix'),
            anchor: SetupMorphAnchor.end,
            // Waiting, it is a status and not an action: it loses the fill.
            primary: !resolving,
            label: resolving ? copy.busy ?? copy.fix : copy.fix,
            onTap: resolving ? null : record.resolveLooperMode,
          ),
        ],
        children: [
          SizedBox(
            height: LoopModeSheet.bodyHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 620,
                  child: Text(
                    copy.body,
                    key: const Key('loop_mode_panel_body'),
                    style: TextStyle(
                      fontSize: 23,
                      color: context.setupPalette.muted,
                      height: 1.45,
                    ),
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
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One row per recorded track: its name, a bar as long as its share of the
/// longest track, and its length. The tracks the action clears are drawn as
/// outlines.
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
    // Eight recorded tracks still fit the box: past four the rows are
    // shorter and closer.
    final compact = recorded.length > 4;
    return Column(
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
    final l10n = context.l10n;
    final bars = this.bars;
    final length = bars != null
        ? l10n.stageBarsFigure(bars)
        : seconds > 0
        ? l10n.loopModeLengthSeconds(seconds.toStringAsFixed(1))
        : '';
    final text = TextStyle(
      color: clears ? context.setupPalette.ink : context.setupPalette.muted,
      fontSize: height < 40 ? 20 : 22,
      fontWeight: clears ? FontWeight.w700 : FontWeight.w400,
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
              child: Text(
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
                      color: clears ? null : context.setupPalette.trackFill,
                      borderRadius: BorderRadius.circular(4),
                      border: clears
                          ? Border.all(
                              color: context.setupPalette.ink,
                              width: 2,
                            )
                          : null,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 20),
            SizedBox(
              width: 140,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerEnd,
                child: Text(length, maxLines: 1, style: text),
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
    final l10n = context.l10n;
    // Four chips one under another; past four, two to a row, so eight still
    // fit the sheet's box.
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = channels.length > 4
            ? (constraints.maxWidth - 10) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final channel in channels)
              SizedBox(
                width: width,
                child: _TrackChip(
                  key: Key('loop_mode_chip_$channel'),
                  dot: capturing
                      ? context.setupPalette.red
                      : context.setupPalette.ink,
                  label: _label(
                    l10n,
                    _trackName(names, channel),
                    facts.of(channel),
                  ),
                ),
              ),
          ],
        );
      },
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
      ArmTrigger.clock => l10n.loopModeChipClock(name),
      null => name,
    };
  }
}

class _TrackChip extends StatelessWidget {
  const new({required this.dot, required this.label, super.key});

  final Color dot;
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    height: 58,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    decoration: BoxDecoration(
      color: context.setupPalette.option,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: context.setupPalette.line, width: 2),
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
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SetupText.rowLabel(context),
          ),
        ),
      ],
    ),
  );
}
