import 'package:companion/common/choice_grid.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/cubit/transport_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The time signatures that the console takes.
final List<(int, int)> kSignatures = [
  for (var beats = 2; beats <= 7; beats++) (beats, 4),
  for (var beats = 5; beats <= 15; beats++) (beats, 8),
];

String signatureText((int, int) signature) => '${signature.$1}/${signature.$2}';

/// Opens [SignatureDialog] over the page, with the page's [TransportCubit].
Future<void> showSignatureDialog(BuildContext context) {
  final transport = context.read<TransportCubit>();
  return showCompanionDialog<void>(
    context: context,
    builder: (_) =>
        BlocProvider.value(value: transport, child: const SignatureDialog()),
  );
}

/// Chooses the beats in a bar.
class const SignatureDialog({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (signature, isLocked) = context
        .select<TransportCubit, ((int, int)?, bool)>(
          (cubit) => (cubit.state.signature, cubit.state.signatureLocked),
        );
    return CompanionDialog(
      title: l10n.playingSignature,
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(10),
        children: [
          // A loop can be recorded while it is open.
          if (isLocked)
            Text(
              l10n.playingSignatureLoops,
              style: context.type.small.copyWith(color: context.colors.sub),
            ),
          ChoiceGrid(
            choices: {
              for (final signature in kSignatures)
                signature: signatureText(signature),
            },
            selected: signature,
            onSelected: isLocked
                ? null
                : context.read<TransportCubit>().setSignature,
            columns: context.isWide ? 6 : 4,
          ),
        ],
      ),
    );
  }
}
