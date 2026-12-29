import 'dart:async';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/download_cubit.dart';
import 'package:companion/takes/cubit/download_sheet_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/download/download_progress.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:takes_repository/takes_repository.dart';

/// Offers every track of [take]. The future holds true once they are here, and
/// null when the player closed it before. The download goes on then.
Future<bool?> showDownloadDialog(BuildContext context, Take take) {
  final download = context.read<DownloadCubit>();
  return showCompanionDialog<bool>(
    context: context,
    builder: (_) => MultiBlocProvider(
      providers: [
        BlocProvider.value(value: download),
        BlocProvider(
          create: (context) => DownloadSheetCubit(
            takeId: take.id,
            console: context.read<ConsoleRepository>(),
            takes: context.read<TakesRepository>(),
            screen: context.read<ScreenRepository>(),
          ),
        ),
      ],
      child: _DownloadDialog(takeId: take.id),
    ),
  );
}

class const _DownloadDialog({required final String takeId})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BlocListener<DownloadCubit, DownloadState>(
      listenWhen: (_, state) => state.finished == takeId,
      // The player can have closed it since the last frame. A second pop would
      // close the page under it.
      listener: (context, _) {
        if (ModalRoute.of(context)?.isCurrent ?? false) {
          Navigator.pop(context, true);
        }
      },
      child: CompanionDialog(
        title: l10n.takesDownloadTitle,
        closeLabel: l10n.close,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: context.scale(14),
          children: [
            Text(
              l10n.takesDownloadText,
              style: context.type.label.copyWith(color: context.colors.sub),
            ),
            _Progress(takeId: takeId),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _Button(takeId: takeId),
            ),
          ],
        ),
      ),
    );
  }
}

/// The bar, and under it how much comes, how far it is or what it waits for.
class const _Progress({required final String takeId}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (download, isComing) = context
        .select<DownloadCubit, (TakeDownload?, bool)>(
          (cubit) =>
              (cubit.state.tracksOf(takeId), cubit.state.areComing(takeId)),
        );
    final DownloadSheetState(:bytes, :isOnline, :stems) = context
        .watch<DownloadSheetCubit>()
        .state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(14),
      children: [
        if (download != null)
          DownloadProgress(download)
        else ...[
          const ProgressBar(0),
          TakeNote(
            isComing
                ? l10n.takesDownloadQueued
                : !isOnline
                ? l10n.takesDownloadOff
                : stems == StemsStatus.coming
                ? l10n.takesComing
                : stems == StemsStatus.none
                ? l10n.takesNoTracks
                : bytes == null
                ? ''
                : sizeText(l10n, bytes),
          ),
        ],
        if (isComing) TakeNote(l10n.takesKeepOpen),
      ],
    );
  }
}

class const _Button({required final String takeId}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final downloads = context.read<DownloadCubit>();
    final isComing = context.select<DownloadCubit, bool>(
      (cubit) => cubit.state.areComing(takeId),
    );
    final canGet = context.select<DownloadSheetCubit, bool>(
      // Nobody starts it before its size is there to read. There is none
      // without tracks.
      (cubit) => cubit.state.isOnline && cubit.state.bytes != null,
    );
    if (isComing) {
      return CompanionButton(
        label: l10n.stop,
        ground: CompanionButtonGround.raised,
        large: true,
        onPressed: () => unawaited(downloads.stop(takeId)),
      );
    }
    return CompanionButton(
      label: l10n.takesDownload,
      ground: CompanionButtonGround.ink,
      large: true,
      onPressed: canGet ? () => unawaited(downloads.getTracks(takeId)) : null,
    );
  }
}
