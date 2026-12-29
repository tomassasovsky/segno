import 'dart:async';

import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_detail.dart';
import 'package:companion/takes/view/take_list.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:takes_repository/takes_repository.dart';

/// The recorded takes: the list, and one of them to listen to.
class const TakesPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => TakesCubit(
      console: context.read<ConsoleRepository>(),
      takes: context.read<TakesRepository>(),
      edits: context.read<EditRepository>(),
    ),
    child: const TakesView(),
  );
}

/// The list beside a take on a wide screen. On a phone, one or the other.
class const TakesView({super.key}) extends StatefulWidget {
  @override
  State<TakesView> createState() => _TakesViewState();
}

class _TakesViewState extends State<TakesView> {
  /// The take goes on when the screen is turned and it moves in the tree.
  final GlobalKey _detail = GlobalKey();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Back from another tab, or from Edit.
    if (TickerMode.valuesOf(context).enabled) {
      unawaited(context.read<TakesCubit>().refresh());
    }
  }

  @override
  Widget build(BuildContext context) {
    final (:open, :first, :isGone) = context
        .select<TakesCubit, ({Take? open, Take? first, bool isGone})>(
          (cubit) => (
            open: cubit.state.open,
            first: cubit.state.takes.firstOrNull,
            isGone: cubit.state.isOpenGone,
          ),
        );
    final wide = context.isWide;
    final shown = wide ? open ?? first : open;
    final detail = shown == null
        ? null
        : KeyedSubtree(
            key: _detail,
            child: isGone && open != null
                ? TakeGone(take: shown)
                : TakeDetail(key: ValueKey(shown.id), take: shown),
          );
    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: context.scale(
              MediaQuery.widthOf(context) > 1100 ? 330 : 300,
            ),
            child: TakeList(selected: shown?.id),
          ),
          Expanded(child: detail ?? const SizedBox.shrink()),
        ],
      );
    }
    return PopScope(
      canPop: open == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.read<TakesCubit>().back();
      },
      child: detail ?? const TakeList(),
    );
  }
}
