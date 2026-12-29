import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/foot_custom_view.dart';
import 'package:segno/theme/theme.dart';

import '../../helpers/text_fit.dart';

/// A mode or command assigned to a Custom pedal fits its strip cell on one
/// line, in English and Spanish, in the face the console draws: 26 bold in
/// a cell a sixth of the strip wide, less its padding. So does All tracks ·
/// Fade. Another track operation names a track, whose name can be any length,
/// and ellipsizes.
void main() {
  setUpAll(loadBundledFonts);

  // Six cells and five 24 px gaps (one with the divider) across the 1872 px
  // strip, each cell padded 12 on both sides.
  const cellText = (1872 - 5 * 24 - 1) / 6 - 24;

  double width(String text) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          fontWeight: FontWeight.w700,
          fontSize: 26,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final measured = painter.width;
    painter.dispose();
    return measured;
  }

  for (final locale in const [Locale('en'), Locale('es')]) {
    test('every mode and command caption fits its cell ($locale)', () async {
      final l10n = await AppLocalizations.delegate.load(locale);
      final captions = [
        for (final action in controlActionCatalogue())
          if (action is ModeAction ||
              action is CommandAction ||
              action ==
                  const TrackOperationAction(
                    operation: TrackOperation.fade,
                    scope: AllTracksScope(),
                  ))
            footCustomActionLabel(
              l10n,
              const [],
              action,
              selected: (channel: 0, undoAlone: true, redoAlone: true),
            ),
        l10n.footCustomStopCapture,
        l10n.footCustomUnavailableAction,
      ];
      final wide = [
        for (final caption in captions)
          if (width(caption) > cellText) caption,
      ];
      expect(wide, isEmpty);
    });
  }
}
