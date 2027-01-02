import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_strip.dart';
import 'package:companion/loop/view/mode_card.dart';
import 'package:companion/loop/view/mode_changed_listener.dart';
import 'package:companion/loop/view/playing_card.dart';
import 'package:companion/loop/view/recording_card.dart';
import 'package:companion/loop/view/starting_card.dart';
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
    child: const PlayingScaffold(child: ModeChangedListener(child: LoopView())),
  );
}

/// How loops record and play: for all tracks, or for the one that is chosen in
/// the strip at the end.
class const LoopView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (channel, hasSettings) = context.select<LoopCubit, (int?, bool)>(
      (cubit) => (cubit.state.channel, cubit.state.recording != null),
    );
    final isWide = context.isWide;
    final spacing = context.spacing;
    final side = EdgeInsets.symmetric(
      horizontal: isWide ? spacing.page : spacing.pagePhone,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: context.scale(isWide ? 18 : 8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: hasSettings
                ? SingleChildScrollView(
                    // The settings of another track start at the top.
                    key: ValueKey(channel),
                    padding: side.copyWith(bottom: spacing.gap),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: context.scale(12),
                      children: [
                        if (channel == null) const ModeCard(),
                        _Cards(isForAll: channel == null),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          Padding(
            padding: isWide ? side : EdgeInsets.zero,
            child: const LoopStrip(),
          ),
        ],
      ),
    );
  }
}

/// The cards in two columns, or one under the other on a phone.
class const _Cards({required final bool isForAll}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final gap = context.scale(12);
    final left = isForAll
        ? const [TempoCard(), StartingCard()]
        : const [RecordingCard()];
    final right = [if (isForAll) const RecordingCard(), const PlayingCard()];
    return context.isWide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: gap,
            children: [
              for (final cards in [left, right])
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: gap,
                    children: cards,
                  ),
                ),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap,
            children: [...left, ...right],
          );
  }
}
