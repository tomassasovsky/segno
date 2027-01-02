import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Opens [dialog] over the page, with the page's [SoundsCubit]. It goes away
/// when another board opens under it, or when [staysWhile] says no.
Future<void> showSoundsDialog(
  BuildContext context,
  Widget dialog, {
  bool Function(SoundsState state)? staysWhile,
}) {
  final spot = context.read<SoundsCubit>().state.spot;
  return showCubitDialog<SoundsCubit, SoundsState>(
    context,
    dialog,
    staysWhile: (state) =>
        state.spot == spot && (staysWhile?.call(state) ?? true),
  );
}
