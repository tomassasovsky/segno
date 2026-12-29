import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/audio_setup/view/level_labels.dart';
import 'package:segno/l10n/l10n.dart';

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  test('a placement names the side and how far, and has a word for the '
      'middle', () {
    expect(routingPlacementLabel(l10n, 0), l10n.routingPanCenter);
    expect(routingPlacementLabel(l10n, -0.5), l10n.routingPanLeftAmount(50));
    expect(routingPlacementLabel(l10n, 1), l10n.routingPanRightAmount(100));
    // Rounding to nothing is the middle, not a 0% side.
    expect(routingPlacementLabel(l10n, 0.001), l10n.routingPanCenter);
  });

  test('a peak reads in dBFS, and as silent below the floor', () {
    expect(routingDbfsLabel(l10n, 1), l10n.routingOutputDbfs('0.0'));
    expect(routingDbfsLabel(l10n, 0.5), l10n.routingOutputDbfs('-6.0'));
    expect(routingDbfsLabel(l10n, 0), l10n.routingOutputSilent);
    expect(routingDbfsLabel(l10n, 0.0001), l10n.routingOutputSilent);
  });
}
