import 'package:companion/pedals/dialogs/add_pedal_dialog.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Puts a pedal of the console at the end of the board of the page.
class const SoundsAddPedalDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => AddPedalDialog(
    groups: context.select<SoundsCubit, List<PedalGroup>>(
      (cubit) => cubit.state.shelf?.groups ?? const [],
    ),
    onAdd: context.read<SoundsCubit>().addPedal,
  );
}
