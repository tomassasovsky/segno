import 'dart:async';

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/send/send_dialog.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// Sends the take as it is edited now.
class const SendButton({
  /// Whether there is room for the word beside the picture.
  required final bool hasWords,
  super.key,
}) extends StatelessWidget {
  void _send(BuildContext context) {
    final cubit = context.read<EditCubit>()..release();
    unawaited(cubit.stop());
    final EditReady(:name, :edit) = cubit.state as EditReady;
    unawaited(
      showSendDialog(
        context,
        takeId: edit.source.takeId,
        name: name,
        songText: context.l10n.takesSendEdited(framesText(edit, edit.length)),
        here: TakeFiles.everyTrack,
        edit: edit,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.takesSend;
    return hasWords
        ? CompanionButton(
            icon: CompanionIcons.send,
            label: label,
            onPressed: () => _send(context),
          )
        : CompanionButton.icon(
            icon: CompanionIcons.send,
            label: label,
            onPressed: () => _send(context),
          );
  }
}
