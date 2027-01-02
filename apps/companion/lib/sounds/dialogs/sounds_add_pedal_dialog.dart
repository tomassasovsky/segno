import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/dialogs/pedal_shelf_dialog.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Puts a pedal of the console at the end of the board of the page.
class const SoundsAddPedalDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => PedalShelfDialog(
    title: context.l10n.soundsAddPedal,
    groups: context.select<SoundsCubit, List<PedalGroup>>(
      (cubit) => cubit.state.shelf?.groups ?? const [],
    ),
    onChosen: (look) {
      context.read<SoundsCubit>().addPedal(look);
      Navigator.pop(context);
    },
  );
}
