import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/cubit/mix_cubit.dart';
import 'package:companion/mix/view/track_strip.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The levels of the console's tracks.
class const MixPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => PlayingScaffold(
    child: MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (context) =>
              MixCubit(console: context.read<ConsoleRepository>()),
        ),
        BlocProvider(
          create: (context) =>
              OutputsCubit(console: context.read<ConsoleRepository>()),
        ),
      ],
      child: const MixView(),
    ),
  );
}

class const MixView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final (count, hasNoLoops) = context.select<MixCubit, (int, bool)>(
      (cubit) => (cubit.state.tracks.length, cubit.state.hasNoLoops),
    );
    return Padding(
      padding: wide
          ? EdgeInsets.fromLTRB(
              context.spacing.page,
              0,
              context.spacing.page,
              context.scale(18),
            )
          : EdgeInsets.fromLTRB(
              context.spacing.pagePhone,
              0,
              context.spacing.pagePhone,
              10,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Top(),
          if (hasNoLoops)
            Padding(
              padding: EdgeInsets.only(bottom: context.scale(12)),
              child: Text(
                context.l10n.mixNoLoops,
                textAlign: TextAlign.center,
                style: context.type.label.copyWith(color: context.colors.label),
              ),
            ),
          Expanded(
            child: wide ? _Columns(count: count) : _Rows(count: count),
          ),
        ],
      ),
    );
  }
}

/// The way to the outputs, over the tracks.
class const _Top() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final hasOutputs = context.select<OutputsCubit, bool>(
      (cubit) => cubit.state.outputs.isNotEmpty,
    );
    if (!hasOutputs) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: context.isWide ? context.scale(10) : 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [OutputsButton(hasIcon: context.isWide)],
      ),
    );
  }
}

/// The tracks side by side, on a tablet.
class const _Columns({required final int count}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Row(
    spacing: 7,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var channel = 0; channel < count; channel++)
        Expanded(child: TrackStrip(channel: channel)),
    ],
  );
}

/// The tracks under each other, on a phone. They share its height, and scroll
/// where they would get too low.
class const _Rows({required final int count}) extends StatelessWidget {
  static const double _gap = 6;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (count == 0) return const SizedBox.shrink();
      final least = TrackStrip.minRowHeight(context);
      final shared = (constraints.maxHeight - _gap * (count - 1)) / count;
      return ListView.separated(
        padding: EdgeInsets.zero,
        physics: shared < least ? null : const NeverScrollableScrollPhysics(),
        itemCount: count,
        separatorBuilder: (_, _) => const SizedBox(height: _gap),
        itemBuilder: (context, channel) => SizedBox(
          height: shared < least ? least : shared,
          child: TrackStrip(channel: channel),
        ),
      );
    },
  );
}
