import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/cubit/playing_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Asks whether the session may open, though it ends something.
Future<bool> showSessionQuestion(
  BuildContext context,
  SessionQuestion question,
) async =>
    await showCompanionDialog<bool>(
      context: context,
      builder: (_) => _SessionQuestionDialog(question: question),
    ) ??
    false;

class const _SessionQuestionDialog({required final SessionQuestion question})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = question.session.name;
    return CompanionDialog(
      title: l10n.playingAskTitle(name),
      actions: [
        CompanionButton(
          label: l10n.cancel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context, false),
        ),
        CompanionButton(
          label: l10n.playingAskOpen,
          ground: CompanionButtonGround.ink,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: Text(
        question.endsRecording
            ? l10n.playingAskRecording(name)
            : l10n.playingAskMusic(name),
        style: context.type.label.copyWith(color: context.colors.label),
      ),
    );
  }
}
