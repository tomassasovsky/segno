import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_card.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How takes start, how long a first loop is and what overdubs do to the
/// layers before them.
class const RecordingCard({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final isForAll = context.select<LoopCubit, bool>(
      (cubit) => cubit.state.channel == null,
    );
    return LoopCard(
      title: context.l10n.loopRecording,
      children: [
        const _Takes(),
        if (isForAll) ...const [_Starts(), _SecondPress()],
        const _Length(),
        const _Layers(),
        if (!isForAll) const _RecordsFrom(),
      ],
    );
  }
}

/// When a new take starts: over the loop, or on the next note.
class const _Takes() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final timing = context.select<LoopCubit, RecordTiming?>(
      (cubit) => cubit.state.timing,
    );
    if (timing == null) return const SizedBox.shrink();
    return LoopField(
      title: l10n.loopTakes,
      setting: LoopSetting.timing,
      children: [
        for (final choices in [
          {
            RecordTiming.immediately: l10n.loopTakesNow,
            RecordTiming.bar: l10n.loopTakesBar,
            RecordTiming.loopStart: l10n.loopTakesLoop,
          },
          {
            RecordTiming.half: l10n.loopTakesNote('1/2'),
            RecordTiming.quarter: l10n.loopTakesNote('1/4'),
            RecordTiming.eighth: l10n.loopTakesNote('1/8'),
            RecordTiming.sixteenth: l10n.loopTakesNote('1/16'),
          },
        ])
          CompanionSegmented<RecordTiming>(
            segments: choices,
            selected: timing,
            onSelected: context.read<LoopCubit>().setTiming,
            expanded: true,
            even: false,
            onCard: true,
          ),
      ],
    );
  }
}

/// What a recording starts on.
class const _Starts() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onSound = context.select<LoopCubit, bool>(
      (cubit) => cubit.state.recording?.onSound ?? false,
    );
    return LoopField(
      title: l10n.loopStarts,
      children: [
        CompanionSegmented<bool>(
          segments: {false: l10n.loopStartsPedal, true: l10n.loopStartsSound},
          selected: onSound,
          onSelected: (onSound) =>
              context.read<LoopCubit>().setOnSound(onSound: onSound),
          expanded: true,
          even: false,
          onCard: true,
        ),
      ],
    );
  }
}

/// What the press does that ends a first loop.
class const _SecondPress() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final overdubs = context.select<LoopCubit, bool>(
      (cubit) => cubit.state.recording?.overdubs ?? false,
    );
    return LoopField(
      title: l10n.loopSecondPress,
      children: [
        CompanionSegmented<bool>(
          segments: {
            false: l10n.loopSecondPlays,
            true: l10n.loopSecondOverdubs,
          },
          selected: overdubs,
          onSelected: (overdubs) =>
              context.read<LoopCubit>().setOverdubs(overdubs: overdubs),
          expanded: true,
          even: false,
          onCard: true,
        ),
      ],
    );
  }
}

/// How long a first loop is, and how it ends.
class const _Length() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LoopCubit>();
    final (bars, setBars, isShared, end) = context
        .select<LoopCubit, (int?, int, bool, FirstLoopEnd?)>(
          (cubit) => (
            cubit.state.bars,
            cubit.state.setBars,
            cubit.state.isLengthShared,
            cubit.state.recording?.end,
          ),
        );
    if (bars == null) return const SizedBox.shrink();
    final hasLength = bars > 0;
    final canStep = hasLength && !isShared;
    return LoopField(
      title: l10n.loopLength,
      setting: LoopSetting.length,
      help: isShared
          ? l10n.loopLengthShared
          : hasLength
          ? switch (end) {
              FirstLoopEnd.byItself => l10n.loopLengthItself(bars),
              FirstLoopEnd.needsTempo => l10n.loopLengthNoTempo,
              FirstLoopEnd.needsClick => l10n.loopLengthNoClick,
              FirstLoopEnd.byPress || null => l10n.loopLengthPress,
            }
          : l10n.loopLengthPress,
      children: [
        Row(
          spacing: context.spacing.gap,
          children: [
            Expanded(
              child: CompanionSegmented<bool>(
                segments: {
                  false: l10n.loopLengthAuto,
                  true: l10n.loopLengthSet,
                },
                selected: hasLength,
                onSelected: isShared
                    ? null
                    : (hasLength) => cubit.setHasLength(hasLength: hasLength),
                expanded: true,
                even: false,
                onCard: true,
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: context.colors.raised.withValues(
                  alpha: canStep ? 1 : .4,
                ),
                borderRadius: BorderRadius.circular(context.spacing.pill),
              ),
              child: CompanionStepper(
                value: l10n.barCount(hasLength ? bars : setBars),
                lessLabel: l10n.loopFewerBars,
                moreLabel: l10n.loopMoreBars,
                isOff: !canStep,
                onLess: bars > 1 ? () => cubit.stepBars(-1) : null,
                onMore: bars < LoopState.mostBars
                    ? () => cubit.stepBars(1)
                    : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// How much the layers fade that were there before an overdub.
class const _Layers() extends StatelessWidget {
  static const int _step = 5;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LoopCubit>();
    final (channel, fade) = context.select<LoopCubit, (int?, int)>(
      (cubit) => (cubit.state.channel, cubit.state.fade ?? 0),
    );
    String textOf(int percent) =>
        percent == 0 ? l10n.loopLayersKeep : l10n.loopLayersPercent(percent);
    int percentAt(double value) => (value * 100 / _step).round() * _step;
    return LoopField(
      title: l10n.loopLayers,
      setting: LoopSetting.layers,
      children: [
        LevelSlider(
          // A finger on the slider of one track does not turn the next one's.
          key: ValueKey(channel),
          label: l10n.loopLayersFade,
          text: textOf(fade),
          textAt: (value) => textOf(percentAt(value)),
          value: fade / 100,
          steps: 100 ~/ _step + 1,
          resetValue: 0,
          onChanged: (value) => cubit.turnFade(percentAt(value)),
          onEnd: cubit.released,
        ),
      ],
    );
  }
}

/// The inputs that the chosen track records.
class const _RecordsFrom() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocBuilder<LoopCubit, LoopState>(
    buildWhen: (previous, current) =>
        previous.track != current.track ||
        !mapEquals(previous.inputs, current.inputs),
    builder: (context, state) => state.inputs.isEmpty
        ? const SizedBox.shrink()
        : LoopField(
            title: context.l10n.moreRecordsFrom,
            children: [
              CompanionChoices<int>(
                choices: state.inputs,
                chosen: {...?state.track?.inputs},
                areToggles: true,
                onTap: context.read<LoopCubit>().switchRecords,
              ),
            ],
          ),
  );
}
