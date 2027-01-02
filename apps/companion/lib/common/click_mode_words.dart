import 'package:companion/l10n/l10n.dart';
import 'package:companion_protocol/companion_protocol.dart';

extension ClickModeWords on ClickMode {
  String text(AppLocalizations l10n) => switch (this) {
    ClickMode.off => l10n.beatClickOff,
    ClickMode.recFirst => l10n.beatClickFirst,
    ClickMode.rec => l10n.beatClickRecording,
    ClickMode.playRec => l10n.beatClickAlways,
  };
}
