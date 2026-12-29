import 'package:companion/l10n/l10n.dart';
import 'package:console_repository/console_repository.dart';

/// What the player can do when there is no link.
enum LinkStep { find, again, pairAgain }

/// What is wrong with the link, and what to do about it.
class const LinkNotice({
  required final String title,
  required final String text,
  required final String stepLabel,
  final LinkStep step = LinkStep.find,
}) {
  /// For a console that [state] is not online with. A page that needs the
  /// console also says what still works without it: [forPage].
  factory of(
    AppLocalizations l10n,
    ConsoleState state, {
    bool forPage = false,
  }) {
    final name = state.console?.name ?? l10n.appTitle;
    return switch (state.refusal) {
      ConsoleRefusal.forgotten => LinkNotice(
        title: l10n.connectForgottenTitle,
        text: l10n.connectForgottenText(name),
        step: LinkStep.pairAgain,
        stepLabel: l10n.connectPairAgain,
      ),
      ConsoleRefusal.consoleTooOld => LinkNotice(
        title: l10n.connectConsoleOldTitle,
        text: l10n.connectConsoleOldText,
        step: LinkStep.again,
        stepLabel: l10n.connectAgain,
      ),
      ConsoleRefusal.appTooOld => LinkNotice(
        title: l10n.connectAppOldTitle,
        text: l10n.connectAppOldText,
        step: LinkStep.again,
        stepLabel: l10n.connectAgain,
      ),
      ConsoleRefusal.replaced => LinkNotice(
        title: l10n.connectReplacedTitle,
        text: l10n.connectReplacedText,
        step: LinkStep.again,
        stepLabel: l10n.connectHere,
      ),
      ConsoleRefusal.tooManyDevices => LinkNotice(
        title: l10n.connectFullTitle,
        text: l10n.connectFullText,
        step: LinkStep.again,
        stepLabel: l10n.connectAgain,
      ),
      ConsoleRefusal.turnedOff => LinkNotice(
        title: l10n.connectTurnedOffTitle,
        text: l10n.connectTurnedOffText,
        step: LinkStep.again,
        stepLabel: l10n.connectAgain,
      ),
      ConsoleRefusal.misunderstood => LinkNotice(
        title: l10n.connectMisunderstoodTitle,
        text: l10n.connectMisunderstoodText,
        step: LinkStep.again,
        stepLabel: l10n.connectAgain,
      ),
      ConsoleRefusal.unreadable => LinkNotice(
        title: l10n.connectUnreadableTitle,
        text: l10n.connectUnreadableText(name),
        step: LinkStep.pairAgain,
        stepLabel: l10n.connectPairAgain,
      ),
      null when state.link == ConsoleLinkStatus.none => LinkNotice(
        title: l10n.connectTitle,
        text: l10n.connectFirstText,
        stepLabel: l10n.connectFind,
      ),
      null => LinkNotice(
        title: l10n.segnoOff,
        text: switch (state.console) {
          _ when forPage => l10n.segnoOffText,
          final console? => l10n.connectOffText(console.name),
          null => l10n.connectOffTextUnknown,
        },
        stepLabel: l10n.connectFind,
      ),
    };
  }
}
