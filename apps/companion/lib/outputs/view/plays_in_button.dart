import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/dialogs/where_it_plays_dialog.dart';
import 'package:companion/outputs/view/source_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The outputs that [source] plays in. A tap opens the dialog that changes
/// them.
class const PlaysInButton({required final PlaySource source, super.key})
    extends StatelessWidget {
  /// The height it takes.
  static double heightOf(BuildContext context) => context.scale(44);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final radius = BorderRadius.circular(context.spacing.pill);
    final shown = context.select<OutputsCubit, (String, String)?>((cubit) {
      final found = cubit.state.find(source);
      if (found == null) return null;
      final names = [
        for (final output in cubit.state.outputs)
          if (found.plays.contains(output.id)) output.name,
      ];
      return (
        found.nameIn(l10n),
        names.isEmpty ? l10n.outputsNowhere : names.join(' + '),
      );
    });
    // The console did not say yet where it plays.
    if (shown == null) return const SizedBox.shrink();
    final (name, outputs) = shown;
    return Center(
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: const Color(0x14FFFFFF)),
        ),
        child: CompanionTap(
          onTap: () => showCubitDialog<OutputsCubit, OutputsState>(
            context,
            WhereItPlaysDialog(source: source),
            staysWhile: (state) =>
                state.outputs.isNotEmpty && state.find(source) != null,
          ),
          label: l10n.outputsWhereNow(name, outputs),
          radius: context.spacing.pill,
          ground: colors.card,
          minSize: Size(44, heightOf(context)),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: scale(16)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: scale(6),
              children: [
                Flexible(
                  child: Text(
                    outputs,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.button.copyWith(color: colors.ink),
                  ),
                ),
                CompanionIcon(
                  CompanionIcons.next,
                  size: scale(16),
                  color: colors.dim,
                  stroke: 2.4,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
