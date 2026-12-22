import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Confirms the destructive thing [title] asks about; resolves true when the
/// user goes through with it.
///
/// **Destructive confirms; reversible does not.** Forgetting a network deletes
/// a credential nothing else holds, and switching looper mode clears every
/// track, so both ask. Disconnecting is undone by tapping the row again, so it
/// does not — a confirm on a reversible action teaches people to dismiss
/// confirms.
///
/// The one modal on this console that is not an editor. Everything a row can
/// answer, a row answers in place; this interrupts because the thing behind it
/// is about to stop existing.
///
/// Drawn to `NETWORK / wifi-forget` and `LOOP / settings-mode-confirm`, which
/// are the same dialog with different words, at full size (#1631): the
/// [ConsoleDialogShell] with a 32 px title and a 24 px body, as the Device
/// page's confirmation.
///
/// The dismissive label is fixed rather than a parameter: "keep it" is the
/// same answer on every one of these, and a per-caller override only invited
/// each surface to invent its own word for "no".
Future<bool> showConsoleConfirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
}) async {
  final l10n = context.l10n;
  final surface = context.surface;
  final confirmed = await showDialog<bool>(
    context: context,
    barrierColor: surface.scrim,
    builder: (dialogContext) {
      final spacing = dialogContext.spacing;
      return Center(
        child: ConsoleDialogShell(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppText(
                title,
                style: TextStyle(
                  color: surface.textPrimary,
                  fontSize: ConsoleDialogShell.titleSize,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: spacing.xl),
              AppText(
                body,
                style: TextStyle(
                  color: surface.textSecondary,
                  fontSize: ConsoleDialogShell.bodySize,
                  height: 1.5,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
              ),
              SizedBox(height: spacing.xl),
              // A Wrap, not a Row: a long confirm label ("Stop loops and
              // switch") takes the next line instead of overflowing. Each
              // button keeps its own width (a Wrap child would otherwise fill
              // the line), so the ordinary pair still sits together at the
              // right.
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: spacing.lg,
                  runSpacing: spacing.lg,
                  children: [
                    IntrinsicWidth(
                      child: ConsoleDialogButton(
                        key: const Key('console_confirm_cancel'),
                        label: l10n.consoleKeepIt,
                        onPressed: () => Navigator.of(dialogContext).pop(false),
                      ),
                    ),
                    IntrinsicWidth(
                      child: ConsoleDialogButton(
                        key: const Key('console_confirm_confirm'),
                        label: confirmLabel,
                        tone: ConsoleDialogTone.destructive,
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  return confirmed ?? false;
}

/// What a [ConsoleDialogButton] is for.
enum ConsoleDialogTone {
  /// The way out — Cancel, Keep it. Card-toned, quietly outlined.
  neutral,

  /// The one that destroys something. Solid, because it is the only control
  /// on this console that cannot be undone by tapping again.
  destructive,
}

/// A button at the foot of a panel or sheet.
///
/// Full size, as the pages it opens over (#1631): 64 high with a 24 px label,
/// the settings pages' own button.
class ConsoleDialogButton extends StatelessWidget {
  /// Creates a [ConsoleDialogButton].
  const new({
    required this.label,
    required this.onPressed,
    this.tone = ConsoleDialogTone.neutral,
    super.key,
  });

  /// Visible caption, and the announced label.
  final String label;

  /// Tap action.
  final VoidCallback onPressed;

  /// What this button is for.
  final ConsoleDialogTone tone;

  /// Height of the button: the full-size pages' 64.
  static const double height = 64;

  /// The label's size: the full-size pages' 24.
  static const double fontSize = 24;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final (background, edge, ink) = switch (tone) {
      ConsoleDialogTone.neutral => (
        surface.cardHigh,
        surface.borderStrong,
        surface.textPrimary,
      ),
      ConsoleDialogTone.destructive => (
        surface.rec,
        surface.rec,
        surface.onAccent,
      ),
    };
    return FocusableTapTarget(
      onTap: onPressed,
      semanticLabel: label,
      borderRadius: 10,
      child: InkWell(
        onTap: onPressed,
        // The tap target is the one focus stop; a focusable InkWell inside it
        // would make the encoder stop twice on one button.
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: height,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: edge),
          ),
          child: AppText(
            label,
            style: TextStyle(
              color: ink,
              fontSize: fontSize,
              height: 1.2,
              leadingDistribution: TextLeadingDistribution.even,
              fontWeight: tone == ConsoleDialogTone.destructive
                  ? FontWeight.w600
                  : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}

/// The console's own dialog shell, from the pen's `Dialog` component: a panel
/// inset from the scrim, radius 17, on the card tone with a strong border.
///
/// Full size, as the pages it opens over (#1631): the Device page dialog's
/// 960 wide panel, 41 inside, rather than the pen's 744 and 25, which were
/// drawn for the tray.
///
/// Extracted rather than hand-rolled per caller. `track_routing_dialog` had
/// these numbers written out and every other dialog on a console surface was a
/// Material `AlertDialog` — which brings Material's radius, Material's padding
/// and Material's `TextButton`s onto a face where nothing else looks like that.
///
/// The scrim is the CALLER's: `showDialog` owns it, and a shell that tried to
/// draw one would put a second scrim over the first. So is the centring: a
/// dialog route offers the whole screen as tight constraints, so a caller
/// wraps the shell in a [Center], or the panel ignores [width] and fills the
/// screen.
class ConsoleDialogShell extends StatelessWidget {
  /// Creates a [ConsoleDialogShell].
  const new({required this.child, this.width = defaultWidth, super.key});

  /// The panel's contents, already laid out as rows.
  final Widget child;

  /// Panel width.
  final double width;

  /// The full-size dialog width, the Device page dialog's.
  static const double defaultWidth = 960;

  /// Gap between the panel and the screen edge, so a tall panel scrolls
  /// rather than running off.
  static const double scrimInset = 29;

  /// Inside the panel, the Device page dialog's.
  static const double padding = 41;

  /// A dialog title's size.
  static const double titleSize = 32;

  /// A dialog body's size.
  static const double bodySize = 24;

  /// The panel's corner.
  static const double radius = 17;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Padding(
      padding: const EdgeInsets.all(scrimInset),
      child: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: Container(
            padding: const EdgeInsets.all(padding),
            decoration: BoxDecoration(
              color: surface.card,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: surface.borderStrong),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
