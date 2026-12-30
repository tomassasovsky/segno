import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pedal_art/pedal_art.dart';

/// The bundled typefaces, the app's own under `assets/fonts/` and the pedals'
/// from `pedal_art`, each with the file that carries its copyright line and
/// licence verbatim.
///
/// Flutter's licence collector only sees Dart packages' `LICENSE` files, so
/// fonts bundled as app assets are invisible to it. The SIL Open Font
/// Licence asks that every copy carry its notice and licence, and Apache 2.0
/// that recipients get a copy of the licence, so the app registers them.
const List<(String, String)> bundledFontLicenses = [
  ('Arimo', 'assets/fonts/LICENSE-Arimo.txt'),
  ('Inter', 'assets/fonts/OFL-Inter.txt'),
  ('JetBrains Mono', 'assets/fonts/OFL-JetBrainsMono.txt'),
  // The stomp pedals' display typefaces (#1501).
  ...kPedalArtFontLicenses,
];

/// Adds the bundled fonts' licences to [LicenseRegistry], so System > About's
/// open-source notices list them beside the packages and the engine's
/// vendored native code.
///
/// Call once at startup, after the binding is initialised. The texts are read
/// lazily, when the registry is first walked. A file that fails to load is
/// reported through [FlutterError.reportError] and left out, so the other
/// fonts, and every package's licence, still list. The files are read from
/// [bundle], the app's [rootBundle] unless given.
void registerFontLicenses({AssetBundle? bundle}) {
  LicenseRegistry.addLicense(() => _fontLicenseEntries(bundle ?? rootBundle));
}

Stream<LicenseEntry> _fontLicenseEntries(AssetBundle bundle) async* {
  for (final (font, path) in bundledFontLicenses) {
    final String text;
    try {
      text = await bundle.loadString(path, cache: false);
    } on Object catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'segno',
          context: ErrorDescription("loading $font's licence"),
        ),
      );
      continue;
    }
    yield LicenseEntryWithLineBreaks([font], text);
  }
}
