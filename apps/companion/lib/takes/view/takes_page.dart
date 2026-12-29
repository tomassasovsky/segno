import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/download_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/download/download_dialog.dart';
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

  /// The take whose download dialog is open.
  String? _downloading;

  /// Edits [take]. Its tracks come first when they are not here.
  Future<void> _edit(Take take) async {
    if (take.here != TakeFiles.everyTrack && !await _download(take)) return;
    if (mounted) EditRoute(takeId: take.id).go(context);
  }

  /// Offers the tracks of [take]. The future holds whether they are here.
  Future<bool> _download(Take take) async {
    _downloading = take.id;
    final isHere = await showDownloadDialog(context, take);
    _downloading = null;
    return isHere ?? false;
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<DownloadCubit, DownloadState>(
        // The dialog says it by opening Edit or the faders.
        listenWhen: (_, state) =>
            state.finished != null && state.finished != _downloading,
        listener: (context, _) =>
            CompanionToasts.of(context).show(context.l10n.takesDownloadDone),
        child: _TakesPanes(
          detailKey: _detail,
          onEdit: _edit,
          onDownload: (take) => unawaited(_download(take)),
        ),
      );
}

class const _TakesPanes({
  required final GlobalKey detailKey,
  required final ValueChanged<Take> onEdit,
  required final ValueChanged<Take> onDownload,
}) extends StatelessWidget {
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
            key: detailKey,
            child: isGone && open != null
                ? TakeGone(take: shown)
                : TakeDetail(
                    key: ValueKey(shown.id),
                    take: shown,
                    onEdit: () => onEdit(shown),
                    onDownload: () => onDownload(shown),
                  ),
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
