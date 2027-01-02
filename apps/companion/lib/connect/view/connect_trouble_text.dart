import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Why it did not work, and what to do.
class const ConnectTroubleText(
  final ConnectTrouble trouble, {
  final bool isCentered = false,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final words = switch (trouble) {
      ConnectTrouble.badAddress => l10n.connectBadAddress,
      ConnectTrouble.noAnswer => l10n.connectNoAnswer,
      ConnectTrouble.turnedOff => l10n.connectTurnedOff,
      ConnectTrouble.notSegno => l10n.connectNotSegno,
      ConnectTrouble.consoleTooOld => l10n.connectConsoleOldText,
      ConnectTrouble.appTooOld => l10n.connectAppOldText,
      ConnectTrouble.wrongCode => l10n.connectWrongCode,
      ConnectTrouble.oldCode => l10n.connectOldCode,
      ConnectTrouble.anotherConsole => l10n.connectAnotherConsole,
      ConnectTrouble.noCodeShown => l10n.connectNoCodeShown,
      ConnectTrouble.tooFast => l10n.connectTooFast,
      ConnectTrouble.notKept => l10n.connectNotKept,
    };
    final align = isCentered ? TextAlign.center : null;
    return Column(
      crossAxisAlignment: isCentered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      spacing: context.scale(8),
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            words,
            textAlign: align,
            style: context.type.label.copyWith(color: context.colors.error),
          ),
        ),
        if (trouble == ConnectTrouble.noAnswer)
          LocalNetworkHint(textAlign: align),
      ],
    );
  }
}

/// An iPhone or iPad does not say that it keeps the app off the network: it
/// looks as if nobody were there.
class const LocalNetworkHint({final TextAlign? textAlign, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.iOS
      ? Text(
          context.l10n.connectLocalNetwork,
          textAlign: textAlign,
          style: context.type.small.copyWith(color: context.colors.sub),
        )
      : const SizedBox.shrink();
}
