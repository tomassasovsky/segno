import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';

/// What the player does with changes a page has not saved.
enum LeaveChoice {
  /// Save them, then leave.
  save,

  /// Leave without them.
  discard,
}

/// Asks what to do with a page's unsaved changes: Cancel stays (null).
///
/// Save is off while the page cannot save them ([canSave]). A page that
/// applies its changes rather than saving them asks with [applies].
Future<LeaveChoice?> showLeaveSheet(
  BuildContext context, {
  bool canSave = true,
  bool applies = false,
}) => showSystemSheet<LeaveChoice>(
  context,
  builder: (_) => _LeaveSheet(canSave: canSave, applies: applies),
);

/// Asks before [child]'s page is left with changes it has not saved.
///
/// It answers Back, Escape and every other way out that can be refused. A
/// page's own Cancel closes the page itself, so it is not asked about.
class LeaveGuard extends StatelessWidget {
  /// Creates a [LeaveGuard].
  const new({
    required this.changed,
    required this.onSave,
    required this.child,
    this.busy = false,
    this.canSave = true,
    this.applies = false,
    super.key,
  });

  /// Whether the page has changes it has not saved.
  final bool changed;

  /// Whether the page is saving, when it cannot be left at all.
  final bool busy;

  /// Whether the changes can be saved as they are.
  final bool canSave;

  /// Whether the page applies its changes rather than saving them.
  final bool applies;

  /// Saves the changes and leaves the page once they are saved.
  final VoidCallback onSave;

  /// The page.
  final Widget child;

  Future<void> _ask(BuildContext context) async {
    final choice = await showLeaveSheet(
      context,
      canSave: canSave,
      applies: applies,
    );
    if (!context.mounted) return;
    switch (choice) {
      case LeaveChoice.save:
        onSave();
      case LeaveChoice.discard:
        Navigator.of(context).pop();
      case null:
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy && !changed,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !busy) unawaited(_ask(context));
    },
    child: child,
  );
}

class _LeaveSheet extends StatelessWidget {
  const new({required this.canSave, required this.applies});

  final bool canSave;
  final bool applies;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final navigator = Navigator.of(context);
    return QuestionSheet(
      key: const Key('leave_sheet'),
      title: applies ? l10n.leaveApplyTitle : l10n.leaveSaveTitle,
      cancelKey: const Key('leave_cancel'),
      answers: [
        SystemButton(
          key: const Key('leave_discard'),
          label: applies ? l10n.leaveDontApply : l10n.leaveDontSave,
          onPressed: () => navigator.pop(LeaveChoice.discard),
        ),
        SystemButton(
          key: const Key('leave_save'),
          label: applies ? l10n.deviceApply : l10n.pedalSetupSave,
          primary: true,
          onPressed: canSave ? () => navigator.pop(LeaveChoice.save) : null,
        ),
      ],
    );
  }
}
