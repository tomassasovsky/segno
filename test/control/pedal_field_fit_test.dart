import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/pedal_field.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/text_fit.dart';

/// What a field on the Pedals tab can show fits it, in English and Spanish,
/// measured in the faces the console draws (SEG-197).
///
/// Press and Hold are 497 px wide beside the two colour fields and show an
/// action's name at 26 px. The Record and Mute field is 308 px wide and
/// shows a hold at 22 px. A value takes up to two lines of the 72 px box.
/// Every English name fits on one. A track's own name can be any length and
/// ends in an ellipsis; the names here are the default ones.
void main() {
  setUpAll(loadBundledFonts);

  /// Whether [text] shows in full in a field [fieldWidth] wide, on [lines]
  /// lines.
  bool fits(
    String text, {
    required double fieldWidth,
    required double fontSize,
    double inset = 22,
    int lines = PedalField.valueLines,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: AppTheme.neon.textTheme.bodyMedium!.merge(
          TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            fontWeight: FontWeight.w400,
            fontSize: fontSize,
            height: PedalField.valueLineHeight,
          ),
        ),
      ),
      maxLines: lines,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: PedalField.valueWidth(fieldWidth, inset: inset));
    final shown = !painter.didExceedMaxLines;
    painter.dispose();
    return shown;
  }

  List<String> actionNames(AppLocalizations l10n) => [
    l10n.actionNone,
    for (final action in controlActionCatalogue())
      controlActionLabel(l10n, const [], action),
  ];

  test('two lines of a value fit the 72 px box', () {
    expect(
      26 * PedalField.valueLineHeight * PedalField.valueLines,
      lessThanOrEqualTo(PedalFieldSurface.height),
    );
  });

  test('every English action name fits a 497 px field on one line', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(
      actionNames(
        l10n,
      ).where((name) => !fits(name, fieldWidth: 497, fontSize: 26, lines: 1)),
      isEmpty,
    );
  });

  for (final locale in const [Locale('en'), Locale('es')]) {
    test('every action name fits a 497 px field ($locale)', () async {
      final l10n = await AppLocalizations.delegate.load(locale);
      expect(
        actionNames(l10n)
            .where((name) => !fits(name, fieldWidth: 497, fontSize: 26)),
        isEmpty,
      );
    });

    test(
      'every Record and Mute hold fits its 308 px field ($locale)',
      () async {
        final l10n = await AppLocalizations.delegate.load(locale);
        final holds = [
          for (final hold in TrackHold.values)
            l10n.pedalSetupHoldValue(trackHoldLabel(l10n, hold)),
          for (final hold in RecordHold.values)
            l10n.pedalSetupHoldValue(recordHoldLabel(l10n, hold)),
        ];
        expect(
          holds.where(
            (value) => !fits(value, fieldWidth: 308, fontSize: 22, inset: 18),
          ),
          isEmpty,
        );
      },
    );
  }
}
