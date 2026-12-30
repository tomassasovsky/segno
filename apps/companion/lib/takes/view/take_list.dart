import 'package:companion/connect/connect.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_row.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Every take, the newest first, or only those with a star.
class const TakeList({
  /// The id of the take beside the list, or null when none shows there.
  final String? selected,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    final takes = context.select<TakesCubit, List<Take>>(
      (cubit) => cubit.state.listed,
    );
    // One time for all of them.
    final now = DateTime.now();
    return CustomScrollView(
      // A phone comes back from a take to where it was.
      key: const PageStorageKey('takes'),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            scale(wide ? 28 : 18),
            scale(wide ? 20 : 12),
            scale(wide ? 12 : 18),
            scale(8),
          ),
          sliver: const SliverToBoxAdapter(child: _Head()),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            scale(wide ? 22 : 12),
            0,
            scale(12),
            scale(20),
          ),
          sliver: takes.isEmpty
              ? const SliverToBoxAdapter(child: _Nothing())
              : SliverList.builder(
                  itemCount: takes.length,
                  itemBuilder: (context, index) => Padding(
                    padding: EdgeInsets.only(bottom: scale(6)),
                    child: TakeRow(
                      take: takes[index],
                      isSelected: takes[index].id == selected,
                      now: now,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class const _Head() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (onlyKept, hasTakes) = context.select<TakesCubit, (bool, bool)>(
      (cubit) => (cubit.state.onlyKept, cubit.state.takes.isNotEmpty),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  l10n.tabTakes,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
            ),
            CompanionButton(
              label: l10n.takesKept,
              icon: CompanionIcons.star,
              on: onlyKept,
              onPressed: context.read<TakesCubit>().toggleOnlyKept,
            ),
          ],
        ),
        if (!context.isWide)
          Transform.translate(
            // Its dot is under the title. What it answers to is wider.
            offset: Offset(-context.scale(17), 0),
            child: const WayToConsole(),
          ),
        if (hasTakes)
          Text(
            l10n.takesStarsHere,
            style: context.type.caption.copyWith(color: context.colors.dim),
          ),
      ],
    );
  }
}

/// Why the list is empty.
class const _Nothing() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = context.select<TakesCubit, String?>(
      (cubit) => switch (cubit.state) {
        TakesState(takes: [_, ...]) => l10n.takesNoneKept,
        TakesState(isTold: true) => l10n.takesNone,
        // It may say so in a moment.
        TakesState(
          link: ConsoleLinkStatus.connecting || ConsoleLinkStatus.online,
        ) =>
          null,
        _ => l10n.takesOff,
      },
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.scale(6),
        vertical: context.scale(16),
      ),
      child: Text(
        text ?? '',
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: context.colors.sub),
      ),
    );
  }
}
