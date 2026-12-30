import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pedal_art/pedal_art.dart';

/// The typefaces that the app brings, each with the file that has its copyright
/// line and its licence.
const List<(String, String)> bundledFontLicenses = [
  ('Inter', 'packages/companion_ui/assets/fonts/OFL-Inter.txt'),
  ...kPedalArtFontLicenses,
];

/// Adds the licences of the fonts to those of the packages, which are all that
/// Flutter finds by itself. They are read when the list is opened. One that
/// cannot be read is reported and left out.
void registerFontLicenses() => LicenseRegistry.addLicense(() async* {
  for (final (font, path) in bundledFontLicenses) {
    final String text;
    try {
      text = await rootBundle.loadString(path, cache: false);
    } on Object catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'companion',
          context: ErrorDescription('loading the licence of $font'),
        ),
      );
      continue;
    }
    yield LicenseEntryWithLineBreaks([font], text);
  }
});
