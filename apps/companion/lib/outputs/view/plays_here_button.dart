import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/dialogs/what_plays_dialog.dart';
import 'package:companion/outputs/view/outputs_pill.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How much plays in an output. A tap opens the dialog that changes it.
class const PlaysHereButton({
  /// The id of the output.
  required final int output,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final shown = context.select<OutputsCubit, (String, int)?>((cubit) {
      final OutputsState(:output, :sources) = cubit.state;
      final found = output(this.output);
      if (found == null) return null;
      return (
        found.name,
        sources.where((source) => source.plays.contains(found.id)).length,
      );
    });
    if (shown == null) return const SizedBox.shrink();
    final (name, count) = shown;
    final style = context.type.button.copyWith(color: context.colors.ink);
    return OutputsPill(
      onTap: () => WhatPlaysDialog.show(context, output),
      label: l10n.outputsPlaysHereNow(name, count),
      children: [
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(l10n.outputsPlaysHere, style: style),
          ),
        ),
        Text('$count', style: style.copyWith(color: context.colors.sub)),
      ],
    );
  }
}
