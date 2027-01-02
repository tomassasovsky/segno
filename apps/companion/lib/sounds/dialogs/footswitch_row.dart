import 'package:companion/common/titled_row.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/footswitch_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Which footswitch turns the pedal at [slot] in [chain], or the whole board of
/// [chain] without one.
class const FootswitchRow({
  required final BoardPlace chain,
  final String? slot,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => FootswitchCubit(
      console: context.read<ConsoleRepository>(),
      chain: chain,
      slot: slot,
    ),
    child: const _FootswitchView(),
  );
}

class const _FootswitchView() extends StatelessWidget {
  /// The choice of no footswitch, which no id is.
  static const _none = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final FootswitchState(:switches, :turning, :canBeNone) = context
        .watch<FootswitchCubit>()
        .state;
    if (switches.isEmpty) return const SizedBox.shrink();
    return TitledRow(
      title: l10n.footswitchTitle,
      child: CompanionChoices<String>(
        choices: {if (canBeNone) _none: l10n.footswitchNone, ...switches},
        chosen: turning.isEmpty ? const {_none} : turning,
        onTap: (id) =>
            context.read<FootswitchCubit>().choose(id == _none ? null : id),
      ),
    );
  }
}
