/// The pictures of Segno's instrument sounds (#1197 D5): one 600 x 330 PNG
/// per sound id, rasterized once from the accepted catalogue's drawings
/// (segno-design `docs/design/instrument-catalogue.js`, `art()`), listed with
/// their SHA-256 in `assets/manifest.json`.
library;

/// The package the pictures are bundled under, for `Image.asset`'s
/// `package`.
const String instrumentArtPackage = 'instrument_art';

/// The picture of sound [soundId]. A sound without one (a later sound this
/// package has no picture for) names a missing asset, which the surface
/// draws as an empty space.
String instrumentArtAsset(String soundId) => 'assets/sounds/$soundId.png';
