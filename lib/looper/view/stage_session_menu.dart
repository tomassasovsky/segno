import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/session/session.dart';

/// The session menu over the stage (SEG-193): Save, Save as… and Rename,
/// opened from the band's session name and hanging under it.
class StageSessionMenuLayer extends StatelessWidget {
  /// Creates a [StageSessionMenuLayer].
  const new({
    required this.onClose,
    required this.onSaveAs,
    required this.onRename,
    super.key,
  });

  /// Hides the menu, after its closing motion.
  final VoidCallback onClose;

  /// Asks for a name to save under. It outlives the menu.
  final VoidCallback onSaveAs;

  /// Asks for the session's new name. It outlives the menu.
  final VoidCallback onRename;

  /// The menu's width: room for `Guardar como…` at the panels' button size.
  static const double width = 380;

  @override
  Widget build(BuildContext context) => StagePanelLayer(
    onClose: onClose,
    width: width,
    corner: Alignment.topLeft,
    semanticLabel: context.l10n.stageSessionMenuLabel,
    panelKey: const Key('stage_session_menu'),
    scrimKey: const Key('stage_session_menu_scrim'),
    builder: (context, close) =>
        _SessionActions(close: close, onSaveAs: onSaveAs, onRename: onRename),
  );
}

/// The three actions. Each closes the menu; only the first one touched acts,
/// so a second tap while the menu closes saves nothing twice.
class _SessionActions extends StatefulWidget {
  const new({
    required this.close,
    required this.onSaveAs,
    required this.onRename,
  });

  final VoidCallback close;
  final VoidCallback onSaveAs;
  final VoidCallback onRename;

  @override
  State<_SessionActions> createState() => _SessionActionsState();
}

class _SessionActionsState extends State<_SessionActions> {
  bool _chosen = false;

  void _choose(VoidCallback action) {
    if (_chosen) return;
    _chosen = true;
    widget.close();
    action();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [
        StagePanelButton(
          key: const Key('stage_session_save'),
          label: l10n.sessionSave,
          onTap: () =>
              _choose(() => unawaited(context.read<SessionCubit>().save())),
        ),
        StagePanelButton(
          key: const Key('stage_session_save_as'),
          label: l10n.sessionSaveAs,
          onTap: () => _choose(widget.onSaveAs),
        ),
        StagePanelButton(
          key: const Key('stage_session_rename'),
          label: l10n.sessionRename,
          onTap: () => _choose(widget.onRename),
        ),
      ],
    );
  }
}
