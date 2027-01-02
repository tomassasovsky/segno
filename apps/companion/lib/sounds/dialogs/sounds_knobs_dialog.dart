import 'dart:async';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/pedals/dialogs/pedal_shelf_dialog.dart';
import 'package:companion/sounds/board/spot_sound.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/copy_pedal_dialog.dart';
import 'package:companion/sounds/dialogs/footswitch_row.dart';
import 'package:companion/sounds/dialogs/pedal_actions.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

/// Every control of [pedal] on the board of the page, and what can be done with
/// it. When it is swapped, those of the pedal that took its place.
class const SoundsKnobsDialog({required final PedalInfo pedal, super.key})
    extends StatefulWidget {
  @override
  State<SoundsKnobsDialog> createState() => _SoundsKnobsDialogState();
}

/// What is in the dialog.
enum _Shown { knobs, swap, copy }

class _SoundsKnobsDialogState extends State<SoundsKnobsDialog> {
  _Shown _shown = _Shown.knobs;

  /// The pedal that is there now. It stays while the dialog of one that is gone
  /// closes.
  late PedalInfo _pedal = widget.pedal;

  void _show(_Shown shown) => setState(() => _shown = shown);

  @override
  Widget build(BuildContext context) {
    final pedal = _pedal =
        context.select<SoundsCubit, PedalInfo?>(
          (cubit) => cubit.state.pedalIn(widget.pedal.slot),
        ) ??
        _pedal;
    final groups = context.select<SoundsCubit, List<PedalGroup>>(
      (cubit) => cubit.state.shelf?.groups ?? const [],
    );
    return switch (_shown) {
      _Shown.knobs => KnobsDialog(
        pedal: pedal,
        picture: _Picture(pedal: pedal),
        knobBuilder: (context, control) =>
            _Knob(pedal: pedal, control: control),
        settings: _Settings(
          pedal: pedal,
          onSwap: groups.isEmpty ? null : () => _show(_Shown.swap),
          onCopy: () => _show(_Shown.copy),
        ),
      ),
      _Shown.swap => PedalShelfDialog(
        title: context.l10n.soundsSwapPedal(pedal.name),
        groups: groups,
        onChosen: (look) {
          unawaited(context.read<SoundsCubit>().swapPedal(pedal, look));
          _show(_Shown.knobs);
        },
      ),
      _Shown.copy => CopyPedalDialog(pedal: pedal),
    };
  }
}

/// What is under the knobs.
class const _Settings({
  required final PedalInfo pedal,
  required final VoidCallback? onSwap,
  required final VoidCallback onCopy,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PedalTime(pedal: pedal),
      if (BoardPlace.tryParse(pedal.chain) case final chain?)
        Padding(
          padding: EdgeInsets.only(bottom: context.scale(14)),
          child: FootswitchRow(
            key: ValueKey(pedal.slot),
            chain: chain,
            slot: pedal.slot,
          ),
        ),
      PedalActions(pedal: pedal, onSwap: onSwap, onCopy: onCopy),
    ],
  );
}

class const _Picture({required final PedalInfo pedal}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // Only what is drawn on it: it has more knobs beside it.
    final (face, isOn) = context.select<SoundsCubit, (FxStompFace?, bool)>((
      cubit,
    ) {
      final settings = cubit.state.settingsOf(pedal);
      return (pedal.face(settings), settings?.on ?? false);
    });
    return PedalSwitch(
      name: pedal.name,
      face: face,
      isOn: isOn,
      onTap: () => context.read<SoundsCubit>().switchPedal(pedal),
    );
  }
}

class const _Knob({
  required final PedalInfo pedal,
  required final PedalControl control,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final value = context.select<SoundsCubit, KnobValue?>(
      (cubit) => cubit.state.settingsOf(pedal)?.values[control.index],
    );
    return SpotSound(
      builder: (context, sound) => PedalKnob(
        control: control,
        value: value,
        color: pedal.light,
        sound: sound,
        onChanged: (setting) => cubit.turnKnob(pedal, control, setting),
        onEnd: () => cubit.releaseKnob(pedal, control),
      ),
    );
  }
}
