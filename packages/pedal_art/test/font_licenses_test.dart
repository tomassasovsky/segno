import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("every typeface a look names comes with its licence, but the app's "
      'own', () {
    expect(
      {for (final spec in kFxStompSpecs.values) spec.font},
      {for (final (font, _) in kPedalArtFontLicenses) font, kFxStompTextFont},
    );
  });

  test('every licence is bundled, with its copyright line', () async {
    for (final (font, path) in kPedalArtFontLicenses) {
      final text = await rootBundle.loadString(path);
      // An asset's key is its path in the repo.
      expect(text, File('../../$path').readAsStringSync(), reason: font);
      expect(text, contains('Copyright'), reason: font);
      expect(text, contains('SIL OPEN FONT LICENSE Version 1.1'), reason: font);
    }
  });
}
