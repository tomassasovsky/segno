import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/dialogs/where_it_plays_dialog.dart';
import 'package:companion/outputs/view/outputs_pill.dart';
import 'package:companion/outputs/view/source_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The outputs that [source] plays in. A tap opens the dialog that changes
/// them.
class const PlaysInButton({required final PlaySource source, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final shown = context.select<OutputsCubit, (String, String)?>((cubit) {
      final found = cubit.state.find(source);
      if (found == null) return null;
      return (found.nameIn(l10n), cubit.state.outputsText(l10n, found));
    });
    // The console did not say yet where it plays.
    if (shown == null) return const SizedBox.shrink();
    final (name, outputs) = shown;
    return OutputsPill(
      onTap: () => WhereItPlaysDialog.show(context, source),
      label: l10n.outputsWhereNow(name, outputs),
      children: [
        Flexible(
          child: Text(
            outputs,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.button.copyWith(color: context.colors.ink),
          ),
        ),
        CompanionIcon(
          CompanionIcons.next,
          size: context.scale(16),
          color: context.colors.dim,
          stroke: 2.4,
        ),
      ],
    );
  }
}
