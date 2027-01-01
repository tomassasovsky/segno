import 'dart:async';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/download_cubit.dart';
import 'package:companion/takes/cubit/send_cubit.dart';
import 'package:companion/takes/download/download_progress.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:takes_repository/takes_repository.dart';

/// Asks what to send of the take [name], makes the files and opens the system's
/// share sheet. With an [edit] it sends that.
Future<void> showSendDialog(
  BuildContext context, {
  required String takeId,
  required String name,

  /// What the song will be, such as its length.
  required String songText,

  /// What of the take is on this device.
  required TakeFiles? here,
  DateTime? at,
  TakeEdit? edit,
}) {
  final download = context.read<DownloadCubit>();
  // Beside the one as it was played, wherever it is saved.
  final fileName = edit == null ? name : context.l10n.takesEditedName(name);
  return showCompanionDialog<void>(
    context: context,
    builder: (_) => MultiBlocProvider(
      providers: [
        BlocProvider.value(value: download),
        BlocProvider(
          create: (context) => SendCubit(
            takeId: takeId,
            name: fileName,
            at: at,
            console: context.read<ConsoleRepository>(),
            takes: context.read<TakesRepository>(),
            edits: context.read<EditRepository>(),
            screen: context.read<ScreenRepository>(),
            edit: edit,
          ),
        ),
      ],
      child: _SendDialog(
        takeId: takeId,
        name: name,
        songText: songText,
        here: here,
      ),
    ),
  );
}

class const _SendDialog({
  required final String takeId,
  required final String name,
  required final String songText,
  required final TakeFiles? here,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final send = context.read<SendCubit>();
    final (kind, isBusy) = context.select<SendCubit, (MixdownKind, bool)>(
      (cubit) => (cubit.state.kind, cubit.state.isBusy),
    );
    final isThere = context.select<SendCubit, bool>(
      (cubit) => cubit.state.isThere,
    );
    final canSend = here != null || isThere;
    final hasTracks = here == TakeFiles.everyTrack;
    return BlocListener<SendCubit, SendState>(
      listenWhen: (_, state) => state.step == SendStep.done,
      // The player can have closed it since the last frame. A second pop would
      // close the page under it.
      listener: (context, _) {
        if (ModalRoute.of(context)?.isCurrent ?? false) {
          Navigator.pop(context);
        }
      },
      child: CompanionDialog(
        title: l10n.takesSendTitle(name),
        closeLabel: l10n.close,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: context.scale(14),
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: context.scale(8),
              children: [
                _Option(
                  title: l10n.takesSendSong,
                  text: songText,
                  isChosen: kind == MixdownKind.song,
                  onTap: isBusy ? null : () => send.choose(MixdownKind.song),
                ),
                _Option(
                  title: l10n.takesSendTracks,
                  text: hasTracks
                      ? l10n.takesSendTracksText
                      : l10n.takesSendNeedsTracks,
                  isChosen: kind == MixdownKind.everyTrack,
                  onTap: isBusy || !hasTracks
                      ? null
                      : () => send.choose(MixdownKind.everyTrack),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Progress(
                  takeId: takeId,
                  isHere: here != null,
                  canSend: canSend,
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: CompanionButton(
                    label: l10n.takesSend,
                    icon: CompanionIcons.send,
                    ground: CompanionButtonGround.ink,
                    large: true,
                    onPressed: canSend && !isBusy
                        ? () => unawaited(send.send())
                        : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One thing to send, white when it is chosen.
class const _Option({
  required final String title,
  required final String text,
  required final bool isChosen,
  required final VoidCallback? onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return CompanionTap(
      onTap: onTap,
      selected: isChosen,
      radius: context.spacing.tileCorner,
      ground: isChosen ? colors.ink : colors.option,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(16),
          vertical: scale(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: context.type.button.copyWith(
                color: isChosen ? colors.onInk : colors.ink,
              ),
            ),
            Text(
              text,
              style: context.type.label.copyWith(
                color: isChosen ? colors.onInkDim : colors.sub,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How far it is, what comes first, or why it did not work.
class const _Progress({
  required final String takeId,
  required final bool isHere,
  required final bool canSend,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final SendState(:step, :progress, :trouble, :isWaiting, :bytes) = context
        .watch<SendCubit>()
        .state;
    final download = context.select<DownloadCubit, TakeDownload?>(
      (cubit) => cubit.state.of(takeId),
    );
    // It keeps its own distance to the button, for often there is nothing.
    final below = EdgeInsets.only(bottom: context.scale(14));
    if (step == SendStep.writing) {
      return Padding(
        padding: below,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: context.scale(8),
          children: [
            ProgressBar(progress),
            Text(
              isWaiting
                  ? l10n.editWaitsForRecording
                  : l10n.takesSendMaking((progress * 100).floor()),
              style: context.type.small.copyWith(color: context.colors.sub),
            ),
          ],
        ),
      );
    }
    // Why it did not come stays there.
    if (!isHere && download != null) {
      return Padding(padding: below, child: DownloadProgress(download));
    }
    final note = switch (trouble) {
      SendTrouble.unreadable => l10n.takesUnreadable,
      SendTrouble.silent => l10n.takesSendSilent,
      SendTrouble.noRoom => l10n.takesSendNoRoom,
      SendTrouble.noMenu => l10n.takesSendNoMenu,
      SendTrouble.pedalsNeedConsole => l10n.takesSendNeedsPedals,
      SendTrouble.pedalsFailed => l10n.takesSendPedalsFailed,
      SendTrouble.pedalsConsoleSpace => l10n.takesSendPedalsSpace,
      null when !canSend => l10n.takesSendOff,
      null when !isHere && bytes != null => l10n.takesSendBrings(
        sizeText(l10n, bytes),
      ),
      null => null,
    };
    return note == null
        ? const SizedBox.shrink()
        : Padding(padding: below, child: TakeNote(note));
  }
}
