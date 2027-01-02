import 'package:companion/common/titled_row.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Whether the time of [pedal] runs free or follows the beat. It is not there
/// for a pedal without one.
class const PedalTime({required final PedalInfo pedal, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onBeat = context.select<SoundsCubit, bool?>(
      (cubit) => cubit.state.settingsOf(pedal)?.onBeat,
    );
    if (onBeat == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: context.scale(14)),
      child: TitledRow(
        title: l10n.soundsTime,
        child: CompanionSegmented<bool>(
          segments: {false: l10n.soundsTimeFree, true: l10n.soundsTimeOnBeat},
          selected: onBeat,
          onSelected: (onBeat) =>
              context.read<SoundsCubit>().setOnBeat(pedal, onBeat: onBeat),
          expanded: true,
          onCard: true,
        ),
      ),
    );
  }
}

/// What can be done with [pedal] as a whole.
class const PedalActions({
  required final PedalInfo pedal,

  /// Shows the pedals to choose another one from. Null while there are none.
  required final VoidCallback? onSwap,

  /// Shows the boards to copy it to.
  required final VoidCallback onCopy,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final swap = CompanionButton(
      label: l10n.soundsSwap,
      icon: CompanionIcons.swap,
      ground: CompanionButtonGround.raised,
      onPressed: onSwap,
    );
    final others = [
      CompanionButton(
        label: l10n.soundsCopyTo,
        icon: CompanionIcons.copy,
        ground: CompanionButtonGround.raised,
        onPressed: onCopy,
      ),
      // A plugin does not say how it comes.
      if (!pedal.plugin)
        CompanionButton(
          label: l10n.soundsReset,
          icon: CompanionIcons.undo,
          ground: CompanionButtonGround.raised,
          onPressed: () => cubit.resetPedal(pedal),
        ),
      RemovePedalButton(onRemove: () => cubit.removePedal(pedal)),
    ];
    final move = _Move(pedal: pedal);
    return context.isWide
        ? Row(
            spacing: 8,
            children: [
              move,
              Expanded(child: _Buttons(buttons: [swap, ...others])),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              // With large text there is no room for both in one row.
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                runSpacing: 8,
                children: [move, swap],
              ),
              _Buttons(buttons: others),
            ],
          );
  }
}

/// [buttons] at the end of as many rows as they need.
class const _Buttons({required final List<Widget> buttons})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.end,
    spacing: 8,
    runSpacing: 8,
    children: buttons,
  );
}

/// Takes [pedal] past the one before it on the cable, or the one after it.
class const _Move({required final PedalInfo pedal}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (place, count) = context.select<SoundsCubit, (int, int)>((cubit) {
      final pedals = cubit.state.cable.pedals;
      return (
        pedals.indexWhere((other) => other.slot == pedal.slot),
        pedals.length,
      );
    });
    final cubit = context.read<SoundsCubit>();
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        ExcludeSemantics(
          child: Text(
            l10n.soundsMove,
            style: context.type.button.copyWith(
              color: context.colors.sub,
              fontSize: context.scale(15),
            ),
          ),
        ),
        CompanionButton.icon(
          icon: CompanionIcons.back,
          label: l10n.soundsMoveEarlier,
          ground: CompanionButtonGround.raised,
          onPressed: place > 0 ? () => cubit.movePedal(pedal, place - 1) : null,
        ),
        CompanionButton.icon(
          icon: CompanionIcons.next,
          label: l10n.soundsMoveLater,
          ground: CompanionButtonGround.raised,
          onPressed: place >= 0 && place < count - 1
              ? () => cubit.movePedal(pedal, place + 1)
              : null,
        ),
      ],
    );
  }
}
