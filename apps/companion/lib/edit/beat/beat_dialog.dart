import 'dart:async';

import 'package:companion/edit/beat/beat_wave.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Shows how the loops are read as bars and beats. The player has looked at
/// them once it closes.
Future<void> showBeatDialog(BuildContext context) async {
  final edit = context.read<EditCubit>();
  final playhead = context.read<PlayheadCubit>();
  final from = playhead.state;
  unawaited(edit.stop());
  await showCompanionDialog<void>(
    context: context,
    builder: (_) => MultiBlocProvider(
      providers: [
        BlocProvider.value(value: edit),
        BlocProvider.value(value: playhead),
      ],
      child: const BeatDialog(),
    ),
  );
  if (edit.isClosed) return;
  await edit.stop();
  if (edit.isClosed) return;
  edit.change((edit) => edit.readAs());
  // It listened to one loop only.
  playhead.goTo(from);
}

/// The bar lines over a loop, and what moves them.
class const BeatDialog({super.key}) extends StatelessWidget {
  /// Room for the tempo beside the steppers.
  static const double _oneRow = 600;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final cubit = context.read<EditCubit>();
    final ready = context.select<EditCubit, EditReady>(
      (cubit) => cubit.state as EditReady,
    );
    final TakeEdit(:bars, :beats, :bpm) = ready.edit;
    final square = beatSquareOf(ready);
    final isClicking = ready.clicked != null;
    void read({int? bars, int? beats}) =>
        cubit.change((edit) => edit.readAs(bars: bars, beats: beats));

    final steppers = Wrap(
      spacing: scale(18),
      runSpacing: scale(14),
      children: [
        _Stepper(
          title: l10n.editRoundIs,
          stepper: CompanionStepper(
            value: l10n.barCount(bars),
            lessLabel: l10n.editFewerBars,
            moreLabel: l10n.editMoreBars,
            onLess: bars > 1 ? () => read(bars: bars - 1) : null,
            onMore: bars < BeatMoves.maxBars
                ? () => read(bars: bars + 1)
                : null,
          ),
        ),
        _Stepper(
          title: l10n.editBeatsInBar,
          stepper: CompanionStepper(
            value: '$beats',
            lessLabel: l10n.editFewerBeats,
            moreLabel: l10n.editMoreBeats,
            onLess: beats > BeatMoves.minBeats
                ? () => read(beats: beats - 1)
                : null,
            onMore: beats < BeatMoves.maxBeats
                ? () => read(beats: beats + 1)
                : null,
          ),
        ),
      ],
    );
    final tempo = _Tempo(bpm!.round());
    return CompanionDialog(
      title: l10n.editBeatTitle,
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: scale(14),
        children: [
          Text(
            l10n.editBeatText,
            style: context.type.label.copyWith(color: context.colors.sub),
          ),
          SizedBox(
            height: scale(context.isWide ? 150 : 110),
            child: BeatWave(ready: ready, square: square),
          ),
          if (MediaQuery.widthOf(context) < _oneRow) ...[
            steppers,
            tempo,
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: steppers),
                tempo,
              ],
            ),
          Wrap(
            spacing: scale(8),
            runSpacing: scale(8),
            children: [
              CompanionButton(
                label: l10n.editHalfAsFast,
                ground: CompanionButtonGround.raised,
                onPressed: bars.isEven ? () => read(bars: bars ~/ 2) : null,
              ),
              CompanionButton(
                label: l10n.editTwiceAsFast,
                ground: CompanionButtonGround.raised,
                onPressed: bars * 2 <= BeatMoves.maxBars
                    ? () => read(bars: bars * 2)
                    : null,
              ),
              CompanionButton(
                label: l10n.editTapAlong,
                ground: CompanionButtonGround.raised,
                onPressed: cubit.tapBeat,
              ),
              CompanionPlayButton(
                playing: isClicking,
                label: isClicking ? l10n.stop : l10n.editListenClick,
                onPressed: () => unawaited(
                  isClicking
                      ? cubit.stop()
                      : cubit.playWithClick(square.column),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class const _Stepper({
  required final String title,
  required final CompanionStepper stepper,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: scale(6),
      children: [
        Text(
          title,
          style: context.type.label.copyWith(
            fontSize: scale(15),
            fontWeight: FontWeight.w600,
            color: context.colors.sub,
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: context.colors.raised,
            borderRadius: BorderRadius.circular(context.spacing.pill),
          ),
          // The ink of its buttons is drawn on it.
          child: Material(type: MaterialType.transparency, child: stepper),
        ),
      ],
    );
  }
}

class const _Tempo(final int bpm) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Semantics(
    // The steppers and the taps change it.
    liveRegion: true,
    label: context.l10n.tempo(bpm),
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: context.scale(8),
      children: [
        Text(
          '$bpm',
          style: context.type.page.copyWith(
            fontSize: context.scale(52),
            letterSpacing: -2,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        Text(
          context.l10n.editBpmUnit,
          style: context.type.label.copyWith(
            fontSize: context.scale(15),
            fontWeight: FontWeight.w600,
            color: context.colors.sub,
          ),
        ),
      ],
    ),
  );
}
