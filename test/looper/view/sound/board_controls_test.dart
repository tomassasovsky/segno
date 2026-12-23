import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/sound/board/board_controls.dart';

void main() {
  test('every pedal just added is as it comes, so Reset has nothing to '
      'change', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    var seen = 0;
    for (final module in kFxModules) {
      final entry = fxLoneModule(module.name, placement: FxPlacement.post)!;
      for (final control in boardControls(l10n, entry)) {
        for (final MapEntry(key: param, :value) in control.asItComes.entries) {
          seen++;
          expect(
            entry.params[param],
            moreOrLessEquals(value, epsilon: 0.0005),
            reason: '${module.name}: ${control.label} ($param)',
          );
        }
      }
    }
    expect(seen, greaterThan(20));
  });
}
