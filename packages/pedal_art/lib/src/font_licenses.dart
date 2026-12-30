/// The pedals' display typefaces (#1501), each with the bundled file that
/// carries its copyright line and licence verbatim.
///
/// Each is under the SIL Open Font Licence, which asks that every copy carry
/// it, and Flutter's licence collector does not see bundled fonts, so an app
/// that declares them registers these. Inter, which the pedals print their
/// labels in (`kFxStompTextFont`), is not listed: it is an app's own typeface
/// too, and the app registers its licence with the rest of the family.
const List<(String, String)> kPedalArtFontLicenses = [
  ('Audiowide', 'packages/pedal_art/lib/fonts/OFL-Audiowide.txt'),
  ('Bebas Neue', 'packages/pedal_art/lib/fonts/OFL-BebasNeue.txt'),
  ('Bungee', 'packages/pedal_art/lib/fonts/OFL-Bungee.txt'),
  ('Fascinate', 'packages/pedal_art/lib/fonts/OFL-Fascinate.txt'),
  ('Lobster', 'packages/pedal_art/lib/fonts/OFL-Lobster.txt'),
  ('Monoton', 'packages/pedal_art/lib/fonts/OFL-Monoton.txt'),
  ('Pacifico', 'packages/pedal_art/lib/fonts/OFL-Pacifico.txt'),
  ('Press Start 2P', 'packages/pedal_art/lib/fonts/OFL-PressStart2P.txt'),
  ('Righteous', 'packages/pedal_art/lib/fonts/OFL-Righteous.txt'),
  ('Rubik Mono One', 'packages/pedal_art/lib/fonts/OFL-RubikMonoOne.txt'),
  ('Rye', 'packages/pedal_art/lib/fonts/OFL-Rye.txt'),
  ('Shrikhand', 'packages/pedal_art/lib/fonts/OFL-Shrikhand.txt'),
  ('Space Mono', 'packages/pedal_art/lib/fonts/OFL-SpaceMono.txt'),
];
