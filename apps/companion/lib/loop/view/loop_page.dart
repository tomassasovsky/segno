import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/tempo_card.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

class const LoopPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (context) =>
            LoopCubit(console: context.read<ConsoleRepository>()),
      ),
      BlocProvider(
        create: (context) =>
            OutputsCubit(console: context.read<ConsoleRepository>()),
      ),
    ],
    child: const PlayingScaffold(child: LoopView()),
  );
}

/// The tempo and the click that loops are recorded to.
class const LoopView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final spacing = context.spacing;
    final side = context.isWide ? spacing.page : spacing.pagePhone;
    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(horizontal: side)
          .copyWith(bottom: spacing.gap),
      child: context.isWide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: context.scale(12),
              children: const [
                Expanded(child: TempoCard()),
                Expanded(child: SizedBox.shrink()),
              ],
            )
          : const TempoCard(),
    );
  }
}
