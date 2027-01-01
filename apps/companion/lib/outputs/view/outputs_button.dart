import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/dialogs/outputs_table_dialog.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Opens the table of what plays in which output. It is not there while the
/// console has no outputs.
class const OutputsButton({
  /// Whether its picture is there too, and not only the word.
  final bool hasIcon = true,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      context.select<OutputsCubit, bool>((cubit) => cubit.state.outputs.isEmpty)
      ? const SizedBox.shrink()
      : CompanionButton(
          label: context.l10n.outputsButton,
          icon: hasIcon ? CompanionIcons.outputs : null,
          onPressed: () => showCubitDialog<OutputsCubit, OutputsState>(
            context,
            const OutputsTableDialog(),
            staysWhile: (state) => state.outputs.isNotEmpty,
          ),
        );
}
