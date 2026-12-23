import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_plan.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_through.dart';

/// The inputs an empty [track] will record, each stereo pair once. Watched.
List<int> watchTrackSources(BuildContext context, int track) =>
    context.select<LooperBloc, List<int>>(
      (b) => {
        for (final input in TrackRoute.of(b.state, track).inputs)
          soundInputShown(b.state, input),
      }.toList(),
    );

/// The outputs [spot] can be heard on now: none for an input that is not
/// heard live. Null for what has none to choose. Watched.
int? watchHeardMask(BuildContext context, SoundSpot spot) {
  final mask = watchSpotMask(context, spot);
  if (spot case ChainSpot(:final destination)
      when destination.kind == FxDestinationKind.liveInput) {
    final off = context.select<MonitorCubit, bool>(
      (c) => c.state.forInput(destination.index).mode == MonitorMode.off,
    );
    if (off) return 0;
  }
  return mask;
}

/// Everything on a board that is not a pedal or a cable: what comes in, where
/// it goes, and the words that say whose pedals are whose.
class BoardAround extends StatelessWidget {
  /// Creates a [BoardAround] for [spot].
  const new({
    required this.spot,
    required this.inputs,
    required this.empty,
    required this.open,
    required this.target,
    required this.plan,
    required this.box,
    required this.motion,
    required this.edits,
    required this.shown,
    required this.onSource,
    required this.onOutputs,
    required this.onThrough,
    required this.onOpen,
    required this.onScroll,
    super.key,
  });

  /// Whose board it is.
  final SoundSpot spot;

  /// The inputs of a track's recording.
  final List<BoardInput> inputs;

  /// Whether it is a track with nothing on it.
  final bool empty;

  /// The input whose pedals show.
  final int open;

  /// The input a pedal is held over, or null.
  final int? target;

  /// How the pedals stand.
  final BoardPlan plan;

  /// How the box of inputs is laid out.
  final InputsBoxPlan box;

  /// What moves it.
  final BoardMotion motion;

  /// What changes it.
  final BoardEdits edits;

  /// Ticks when the encoder turned the level.
  final ValueListenable<int> shown;

  /// Opens what can be chosen about what comes in.
  final VoidCallback onSource;

  /// Opens the outputs.
  final VoidCallback onOutputs;

  /// Opens Monitor through track.
  final VoidCallback onThrough;

  /// Told which input of the box was tapped.
  final ValueChanged<int> onOpen;

  /// Told how far the box was dragged.
  final ValueChanged<double> onScroll;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final spot = this.spot;
    final here = edits.here;
    final input = switch (spot) {
      ChainSpot(:final destination)
          when destination.kind == FxDestinationKind.liveInput =>
        destination.index,
      _ => null,
    };
    final mask = watchHeardMask(context, spot);
    final playing = mask == null
        ? null
        : [
            for (final each in watchOutputs(context, mask))
              if (outputMaskDrivesBus(mask, each.bus)) each.name,
          ];
    final outputs = switch (playing) {
      null =>
        spot is ChainSpot && !spot.destination.isAllTracks
            ? watchSpotName(context, spot)
            : null,
      [] => l10n.boardNotPlaying,
      [final one] => one,
      [final one, final two] => '$one + $two',
      _ => l10n.boardOutputs(playing.length),
    };
    final names = [
      for (final each in inputs) watchInputName(context, each.input),
    ];
    final others = [
      for (final (i, name) in names.indexed)
        if (i != open) name,
    ];
    return Stack(
      children: [
        switch (plan.shape) {
          BoardShape.line when inputs.isNotEmpty => BoardSource(
            glyphs: [watchInputGlyph(context, inputs.first.input)],
            label: names.first,
            top: 400,
          ),
          BoardShape.line => _Source(spot: spot, empty: empty, onTap: onSource),
          BoardShape.pair => Stack(
            children: [
              for (final (i, each) in inputs.indexed)
                BoardSource(
                  glyphs: [watchInputGlyph(context, each.input)],
                  label: names[i],
                  top: 230.0 + i * 350,
                  small: true,
                ),
            ],
          ),
          BoardShape.box => Stack(
            children: [
              BoardInputsBox(
                inputs: inputs,
                plan: box,
                open: open,
                target: target,
                motion: motion,
                onOpen: onOpen,
                onScroll: onScroll,
              ),
              BoardOwnLabel(
                text: l10n.boardOnly(names[open]),
                left: 235,
                right: plan.junction,
              ),
              BoardOwnLabel(
                text: names.length == 2
                    ? l10n.boardBothInputs
                    : l10n.boardAllInputs(names.length),
                left: plan.junction + 20,
                right: 1540,
              ),
            ],
          ),
        },
        BoardSpeaker(
          key: ValueKey(spot),
          spot: spot,
          top: input == null ? 300 : 150,
          shown: shown,
          onLevel: (level) => edits.setLevel(spot, level),
          onLevelKept: (before) => edits.keepLevel(spot, before, at: here),
          outputs: outputs,
          onOutputs: mask == null ? null : onOutputs,
        ),
        if (input != null)
          BoardRecordsTo(
            input: input,
            onChanged: (channel, {required on}) =>
                edits.setRecords(channel, input, on: on),
          ),
        if (spot case ChainSpot(:final destination)
            when destination.kind == FxDestinationKind.recordedTrack &&
                !destination.isAllTracks)
          BoardThroughPad(
            channel: destination.index,
            refused: edits.throughRefused == destination.index,
            onTap: onThrough,
          ),
        if (plan.shape == BoardShape.box)
          BoardLoomLabel(
            text: others.length == 1
                ? others.single
                : l10n.boardOtherInputs(others.length),
            motion: motion,
            junction: plan.junction,
          ),
      ],
    );
  }
}

/// What comes into a board with one cable.
class _Source extends StatelessWidget {
  const new({required this.spot, required this.empty, required this.onTap});

  final SoundSpot spot;
  final bool empty;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final spot = this.spot;
    if (spot case ChainSpot(:final destination) when empty) {
      final sources = watchTrackSources(context, destination.index);
      return BoardSource(
        glyphs: sources.isEmpty
            ? const [BoardGlyph.plus]
            : [
                for (final input in sources.take(2))
                  watchInputGlyph(context, input),
              ],
        label: switch (sources.length) {
          0 => l10n.boardChooseRecord,
          > 2 => l10n.boardInputs(sources.length),
          _ => [
            for (final input in sources) watchInputName(context, input),
          ].join(' + '),
        },
        top: 400,
        onTap: onTap,
      );
    }
    final (glyph, label, jack) = switch (spot) {
      PlayerSpot() => (
        watchSpotGlyph(context, spot),
        watchSpotName(context, spot),
        false,
      ),
      ChainSpot(:final destination) => switch (destination.kind) {
        FxDestinationKind.liveInput => (
          watchInputGlyph(context, destination.index),
          watchInputName(context, destination.index),
          destination.index < kInstrumentSourceBase,
        ),
        FxDestinationKind.recordedTrack => (
          BoardGlyph.mix,
          l10n.boardAllTracks,
          false,
        ),
        FxDestinationKind.output => (
          BoardGlyph.mix,
          l10n.boardEverything,
          false,
        ),
      },
    };
    return BoardSource(
      glyphs: [glyph],
      label: label,
      top: 400,
      onTap: jack ? onTap : null,
    );
  }
}
