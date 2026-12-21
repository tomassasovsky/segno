import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

import '../../helpers/text_fit.dart';

/// The held actions the row under the columns names fit a hold card on one
/// line, in English and Spanish, beside the HOLD tag: 24 bold, from the
/// tag's right edge plus its 12 px gap to the card's 12 px inner padding.
/// Strings that carry a track name are measured with the default name.
void main() {
  setUpAll(loadBundledFonts);

  // A sixth of the 1872 px strip less its five gaps, less the 2 px border.
  const card = (1872 - 5 * 24 - 1) / 6 - 4;

  double width(String text, double size, {double spacing = 0}) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          fontWeight: spacing == 0 ? FontWeight.w700 : FontWeight.w800,
          fontSize: size,
          letterSpacing: spacing,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final measured = painter.width;
    painter.dispose();
    return measured;
  }

  for (final locale in const [Locale('en'), Locale('es')]) {
    test('every held action of the row fits its card ($locale)', () async {
      final l10n = await AppLocalizations.delegate.load(locale);
      final tag = 10 + width(l10n.footHoldTag, 13, spacing: 1.2) + 12;
      final room = card - tag - 12 - 12;
      final track = l10n.defaultTrackName(2);
      final holds = [
        l10n.footFadeResetDefault,
        l10n.footFadeReset(track),
        l10n.footFadeDefaultTimeShort,
        l10n.footMixerPercent(100),
        l10n.signalSectionTracks,
        l10n.signalSectionInputs,
        l10n.footPedalUndo,
        l10n.actionNewLoop,
        '440 ${l10n.footTunerHzUnit}',
      ];
      final wide = [
        for (final hold in holds)
          if (width(hold, 24) > room) hold,
      ];
      expect(wide, isEmpty);
    });
  }
}
