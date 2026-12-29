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
import 'package:segno/looper/view/sound/board/board_cables.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_plan.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_through.dart';
import 'package:segno/looper/view/sound/board/board_trails.dart';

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
int? watchHeardMask(BuildContext context, ChainSpot spot) {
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

/// What the pedals that all [count] inputs of a track share are called.
String boardSharedName(AppLocalizations l10n, int count) =>
    count == 2 ? l10n.boardBothInputs : l10n.boardAllInputs(count);

/// Everything on a board that is not a pedal or a cable: what comes in, where
/// it goes, and the words that say whose pedals are whose.
class BoardAround extends StatelessWidget {
  /// Creates a [BoardAround] for [spot].
  const new({
    required this.spot,
    required this.inputs,
    required this.counts,
    required this.cables,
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
    required this.trails,
    required this.onTrails,
    required this.onOpen,
    required this.onScroll,
    super.key,
  });

  /// Whose board it is.
  final ChainSpot spot;

  /// The inputs of a track's recording.
  final List<BoardInput> inputs;

  /// How many pedals of its own each of them has.
  final List<int> counts;

  /// The board's cables.
  final BoardCables cables;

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

  /// Whether the echoes of a track's pedals ring out, or null with none.
  final BoardTrails? trails;

  /// Opens Trails.
  final VoidCallback onTrails;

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
        spot.destination.isAllTracks
            ? const <String>[]
            : [watchSpotName(context, spot)],
      [] => [l10n.boardNotPlaying],
      [_] || [_, _] => playing,
      _ => [l10n.boardOutputs(playing.length)],
    };
    final names = [
      for (final each in inputs) watchInputName(context, each.input),
    ];
    final glyphs = [
      for (final each in inputs) watchInputGlyph(context, each.input),
    ];
    final notes = [
      for (final each in inputs) watchInputNote(context, each.input),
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
            note: watchInputNote(context, inputs.first.input),
            top: 400,
          ),
          BoardShape.line => _Source(spot: spot, empty: empty, onTap: onSource),
          BoardShape.pair || BoardShape.rows => AnimatedBuilder(
            animation: motion,
            builder: (context, _) => Stack(
              children: [
                for (final (i, name) in names.indexed)
                  BoardSource(
                    glyphs: [glyphs[i]],
                    label: name,
                    note: notes[i],
                    top: motion.value('source$i', or: plan.sourceAt(i)) - 56,
                    small: true,
                  ),
                if (plan.shape == BoardShape.rows)
                  BoardBothSources(
                    glyphs: glyphs,
                    label: boardSharedName(l10n, names.length),
                    centre: plan.rows.last.band.center.dy,
                  ),
              ],
            ),
          ),
          BoardShape.box => Stack(
            children: [
              BoardInputsBox(
                inputs: inputs,
                counts: counts,
                plan: box,
                open: open,
                target: target,
                motion: motion,
                onOpen: onOpen,
                onScroll: onScroll,
              ),
              // They go with the junction between them.
              AnimatedBuilder(
                animation: motion,
                builder: (context, _) {
                  // From 0, with the shared pedals open, to 1.
                  final own =
                      (motion.value('junction', or: plan.junction) - 470) / 870;
                  double mix(double shared, double mine) =>
                      shared + (mine - shared) * own;
                  return Stack(
                    children: [
                      BoardOwnLabel(
                        text: l10n.boardOnly(names[open]),
                        centre: mix(340, 781),
                        top: mix(318, 122),
                        width: mix(240, 700),
                      ),
                      BoardOwnLabel(
                        text: boardSharedName(l10n, names.length),
                        centre: mix(1019, 1455),
                        top: mix(122, 318),
                        width: mix(700, 200),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        },
        BoardSpeaker(
          key: ValueKey(spot),
          spot: spot,
          top: input == null ? 300 : 150,
          // An input's cable splits on the left of the words.
          width: input == null ? 360 : 236,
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
        if (spot.destination.kind == FxDestinationKind.recordedTrack &&
            !spot.destination.isAllTracks) ...[
          BoardThroughLine(
            channel: spot.destination.index,
            refused: edits.throughRefused == spot.destination.index,
            onTap: onThrough,
          ),
          BoardTrailsLine(
            key: ValueKey(('board_trails_line', spot)),
            trails: trails,
            onTap: onTrails,
          ),
        ],
        if (plan.shape == BoardShape.box)
          BoardLoomLabel(
            text: others.length == 1
                ? others.single
                : l10n.boardOtherInputs(others.length),
            motion: motion,
            cables: cables,
          ),
      ],
    );
  }
}

/// What comes into a board with one cable.
class _Source extends StatelessWidget {
  const new({required this.spot, required this.empty, required this.onTap});

  final ChainSpot spot;
  final bool empty;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final destination = spot.destination;
    if (empty) {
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
    final (glyph, label, jack) = switch (destination.kind) {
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
      FxDestinationKind.output => (BoardGlyph.mix, l10n.boardEverything, false),
    };
    return BoardSource(
      glyphs: [glyph],
      label: label,
      top: 400,
      onTap: jack ? onTap : null,
    );
  }
}
