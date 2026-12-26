import 'package:audio_values/audio_values.dart'
    show mixerGainAt, mixerTravelFor;
import 'package:companion/beat/cubit/beat_cubit.dart';
import 'package:companion/beat/view/beat_choices.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The time signatures that the console takes.
final List<(int, int)> kSignatures = [
  for (var beats = 2; beats <= 7; beats++) (beats, 4),
  for (var beats = 5; beats <= 15; beats++) (beats, 8),
];

String signatureText((int, int) signature) => '${signature.$1}/${signature.$2}';

extension ClickModeWords on ClickMode {
  String text(AppLocalizations l10n) => switch (this) {
    ClickMode.off => l10n.beatClickOff,
    ClickMode.recFirst => l10n.beatClickFirst,
    ClickMode.rec => l10n.beatClickRecording,
    ClickMode.playRec => l10n.beatClickAlways,
  };
}

extension RecordTimingWords on RecordTiming {
  String text(AppLocalizations l10n) => switch (this) {
    RecordTiming.immediately => l10n.beatTimingNow,
    RecordTiming.loopStart => l10n.beatTimingLoop,
    RecordTiming.bar => l10n.beatTimingBar,
    RecordTiming.half => l10n.beatTimingHalf,
    RecordTiming.quarter => l10n.beatTimingQuarter,
    RecordTiming.eighth => l10n.beatTimingEighth,
    RecordTiming.sixteenth => l10n.beatTimingSixteenth,
  };
}

/// Opens [dialog] over the page, with the page's [BeatCubit].
Future<void> showBeatDialog(BuildContext context, Widget dialog) {
  final beat = context.read<BeatCubit>();
  return showCompanionDialog<void>(
    context: context,
    builder: (_) => BlocProvider.value(value: beat, child: dialog),
  );
}

/// Chooses the kit that the pads play, and its sound.
class const KitDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final beat = context.read<BeatCubit>();
    final state = context.watch<BeatCubit>().state;
    final columns = context.isWide ? 4 : 2;
    return CompanionDialog(
      title: l10n.beatKit,
      closeLabel: l10n.close,
      actions: [
        if (state.canAddKit)
          CompanionButton(
            label: l10n.beatAddKit,
            icon: CompanionIcons.add,
            onPressed: beat.addKit,
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(10),
        children: [
          BeatChoices(
            choices: {for (final kit in state.kits) kit.id: kit.name},
            selected: state.kit?.id,
            onSelected: beat.chooseKit,
            columns: columns,
          ),
          if (state.sound case final sound?) ...[
            _Heading(l10n.beatSound),
            BeatChoices(
              choices: {for (final sound in state.sounds) sound.id: sound.name},
              selected: sound.id,
              onSelected: beat.setSound,
              columns: columns,
            ),
          ],
        ],
      ),
    );
  }
}

/// Chooses the beats in a bar.
class const SignatureDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final beat = context.read<BeatCubit>();
    final (signature, isLocked) = context
        .select<BeatCubit, ((int, int)?, bool)>(
          (cubit) => (cubit.state.signature, cubit.state.signatureLocked),
        );
    return CompanionDialog(
      title: l10n.beatSignature,
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(10),
        children: [
          // A loop can be recorded while it is open.
          if (isLocked) _Explanation(l10n.beatSignatureLoops),
          BeatChoices(
            choices: {
              for (final signature in kSignatures)
                signature: signatureText(signature),
            },
            selected: signature,
            onSelected: isLocked ? null : beat.setSignature,
            columns: context.isWide ? 6 : 4,
          ),
        ],
      ),
    );
  }
}

/// Chooses when the click is heard, and how loud.
class const ClickDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final beat = context.read<BeatCubit>();
    final click = context.select<BeatCubit, ClickInfo?>(
      (cubit) => cubit.state.click,
    );
    return CompanionDialog(
      title: l10n.beatClick,
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(10),
        children: [
          BeatChoices(
            choices: {
              for (final mode in const [
                ClickMode.off,
                ClickMode.recFirst,
                ClickMode.rec,
                ClickMode.playRec,
              ])
                mode: mode.text(l10n),
            },
            selected: click?.mode,
            onSelected: beat.setClickMode,
            columns: context.isWide ? 4 : 2,
          ),
          if (click != null)
            LevelSlider(
              label: l10n.beatClickLevel,
              text: levelText(l10n, click.gain),
              textAt: (travel) => levelText(l10n, mixerGainAt(travel)),
              value: mixerTravelFor(click.gain),
              resetValue: mixerTravelFor(1),
              onStart: beat.clickLevelTouched,
              onChanged: (travel) => beat.clickLevelTurned(mixerGainAt(travel)),
              onEnd: beat.levelReleased,
            ),
        ],
      ),
    );
  }
}

/// Chooses when a press on Record takes effect.
class const TimingDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final timing = context.select<BeatCubit, RecordTiming?>(
      (cubit) => cubit.state.click?.timing,
    );
    return CompanionDialog(
      title: l10n.beatTiming,
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(10),
        children: [
          _Explanation(l10n.beatTimingText),
          BeatChoices(
            choices: {
              for (final timing in RecordTiming.values)
                timing: timing.text(l10n),
            },
            selected: timing,
            onSelected: context.read<BeatCubit>().setTiming,
            columns: context.isWide ? 4 : 2,
          ),
        ],
      ),
    );
  }
}

class const _Heading(final String text) extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      Semantics(header: true, child: Text(text, style: context.type.name));
}

class const _Explanation(final String text) extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      Text(text, style: context.type.small.copyWith(color: context.colors.sub));
}
