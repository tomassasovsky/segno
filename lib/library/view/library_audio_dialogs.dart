import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// One button of a [LibraryAudioDialog].
class LibraryDialogAction {
  /// Creates an action labelled [label] that closes the dialog with [value].
  const new({
    required this.key,
    required this.role,
    required this.label,
    required this.value,
  });

  /// The button's key.
  final Key key;

  /// Its label.
  final String label;

  /// What the dialog answers when it is pressed.
  final Object value;

  /// Which of the pen's buttons it is, which sets its size and fill.
  final LibraryDialogRole role;
}

/// The backup questions' buttons, with their widths and fills.
enum LibraryDialogRole {
  /// Outlined `Cancel`, 125 wide.
  cancel(width: 125, tone: LoopButtonTone.outlined),

  /// Filled `Keep both`, 167 wide.
  keepBoth(width: 167, tone: LoopButtonTone.accent),

  /// Filled `Retry`, 112 wide (pen 34).
  retry(width: 112, tone: LoopButtonTone.accent),

  /// Outlined `Replace`, 139 wide (pen 34's backup name match).
  replaceBackup(width: 139, tone: LoopButtonTone.outlined);

  new({required this.width, required this.tone});

  /// The button's width.
  final double width;

  /// Its fill.
  final LoopButtonTone tone;
}

/// The Library's dialog panel: section 34's 900-wide backup one.
enum LibraryDialogPanel {
  /// Pen 34 `Matching backup name` and `Retry an interrupted copy`.
  backup(width: 900);

  new({required this.width});

  /// The panel's width.
  final double width;
}

/// The Backups questions' dialog (pen 34): a panel with a title, one line,
/// and its actions at the trailing edge.
class LibraryAudioDialog extends StatelessWidget {
  /// Creates a dialog.
  const new({
    required this.title,
    required this.actions,
    required this.panel,
    this.body,
    super.key,
  });

  /// Which panel it is, which sets its width.
  final LibraryDialogPanel panel;

  /// The question.
  final String title;

  /// The line under it.
  final String? body;

  /// The answers at the foot, right-aligned.
  final List<LibraryDialogAction> actions;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Center(
      child: Material(
        color: Colors.transparent,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            width: panel.width,
            padding: const EdgeInsets.all(41),
            decoration: BoxDecoration(
              color: surface.cardHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: surface.borderStrong),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppText(
                  title,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 32,
                    height: 1.15,
                  ),
                ),
                if (body case final body?) ...[
                  const SizedBox(height: 24),
                  AppText(
                    body,
                    style: TextStyle(
                      color: surface.textSecondary,
                      fontSize: 24,
                      height: 1.2,
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    for (final (i, a) in actions.indexed) ...[
                      if (i > 0) const SizedBox(width: 16),
                      _DialogButton(action: a),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One of [LibraryAudioDialog]'s answers, which closes the dialog with its
/// value.
class _DialogButton extends StatelessWidget {
  const new({required this.action});

  final LibraryDialogAction action;

  @override
  Widget build(BuildContext context) => LoopOutlinedButton(
    key: action.key,
    width: action.role.width,
    label: action.label,
    tone: action.role.tone,
    onTap: () => Navigator.of(context).pop(action.value),
  );
}
