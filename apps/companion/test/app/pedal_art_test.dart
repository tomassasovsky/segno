import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the app bundles every typeface a pedal is drawn in, and its licence '
      'and the finish tiles', () async {
    // A family that is missing is drawn in another face, in silence.
    final manifest = jsonDecode(
      await rootBundle.loadString('FontManifest.json'),
    ) as List<dynamic>;
    expect(
      {
        for (final entry in manifest.cast<Map<String, dynamic>>())
          entry['family'],
      },
      containsAll({
        kFxStompTextFont,
        for (final spec in kFxStompSpecs.values) spec.font,
      }),
    );

    for (final asset in [
      for (final (_, licence) in kPedalArtFontLicenses) licence,
      ...FxStompTextures.assets.values,
    ]) {
      expect((await rootBundle.load(asset)).lengthInBytes, isPositive);
    }
  });
}
