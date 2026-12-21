import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// The stage chrome's colours as the redesign boards draw them (SEG-227,
/// `STAGE / Top band`, `STAGE / Menu open`, `STAGE / Menu and Lock`). The
/// band, its buttons, the menu sheet and the lock use these values exactly.
abstract final class StagePalette {
  /// The band's ground.
  static const Color band = Color(0xFF050506);

  /// The rule under the band.
  static const Color bandRule = Color(0xFF1A1A1F);

  /// Primary text.
  static const Color ink = Color(0xFFF3F4F7);

  /// Secondary text.
  static const Color muted = Color(0xFFA0A0AA);

  /// A band button's fill.
  static const Color button = Color(0xFF111115);

  /// A band button's edge, and the menu's sheet and tile edges.
  static const Color edge = Color(0xFF2E2E36);

  /// A band button's fill while pressed.
  static const Color buttonPressed = Color(0xFF26262C);

  /// A band button's edge while pressed.
  static const Color edgePressed = Color(0xFF4A4A55);

  /// The menu sheet.
  static const Color sheet = Color(0xFF0D0D10);

  /// A menu tile.
  static const Color tile = Color(0xFF15151A);

  /// The dot on Record performance.
  static const Color record = Color(0xFFFF3B4E);

  /// The sheet's shadow.
  static const Color shadow = Color(0x99000000);

  /// The lock's hint.
  static const Color toast = Color(0xFF17171C);

  /// The fill of the hold that unlocks.
  static const Color hold = Color(0xFF38BDF8);

  /// The stage under the menu, dimmed to 40%.
  static const Color scrim = Color(0x99050506);

  /// A stage column's ground (`FOOT / *`).
  static const Color column = Color(0xFF0B0B0E);

  /// The well inside a column: a meter's ground, a mode's panel.
  static const Color well = Color(0xFF08080A);

  /// A loop bar's unlit segment.
  static const Color segment = Color(0xFF1E1E24);

  /// A bar tile a length change keeps (Multiply, Divide).
  static const Color tileOn = Color(0xFF2A2A30);

  /// A bar tile a length change would add.
  static const Color tileOff = Color(0xFF101014);

  /// The beat ticks inside a kept bar tile.
  static const Color tickOn = Color(0xFF3A3A42);

  /// A loop bar's fill in a foot mode, where the loops go grey.
  static const Color segmentGrey = Color(0xFF6A6A74);

  /// A muted or empty loop's bar fill in a foot mode.
  static const Color segmentMuted = Color(0xFF34343C);

  /// A column's number and other faint text.
  static const Color faint = Color(0xFF5A5A64);

  /// Small secondary text: counts, notes.
  static const Color dim = Color(0xFF8C8C96);

  /// Text on a lit pedal card.
  static const Color onCard = Color(0xFF050506);

  /// The dark row a held action sits on, under its card.
  static const Color holdRow = Color(0xFF17171C);

  /// A pedal cell that is not lit.
  static const Color cellDark = Color(0xFF0D0D10);

  /// The outline of a pedal cell that does nothing.
  static const Color cellInert = Color(0xFF2A2A30);

  /// Text on an outlined pedal cell.
  static const Color soft = Color(0xFFD4D4DA);

  /// A grey loop's meter, top and foot (Foot mode colours = Pedal colours).
  static const List<Color> meterGrey = [Color(0xFF4A4A52), Color(0xFF222228)];

  /// A muted loop's grey meter, top and foot.
  static const List<Color> meterGreyMuted = [
    Color(0xFF34343C),
    Color(0xFF1A1A1F),
  ];

  /// A playing loop's meter, top and foot.
  static const List<Color> meterPlay = [Color(0xFF5BE85A), Color(0xFF1F7A1E)];

  /// An overdubbing loop's meter, top and foot.
  static const List<Color> meterDub = [Color(0xFFFFC24D), Color(0xFF8A5A05)];

  /// A muted loop's meter, top and foot.
  static const List<Color> meterMute = [Color(0xFF6B6B75), Color(0xFF2E2E36)];

  /// Playing green: a playing loop's bar, and Mute mode's colour.
  static const Color play = Color(0xFF4CDA4A);

  /// Overdub amber.
  static const Color dub = Color(0xFFFFB020);

  /// Recording red.
  static const Color rec = Color(0xFFFF3B4E);

  /// A muted loop's bar.
  static const Color mute = Color(0xFF6B6B75);

  /// The Mixer foot mode's colour.
  static const Color mixerMode = Color(0xFF2DD4BF);

  /// The FX foot mode's colour.
  static const Color fxMode = Color(0xFFA78BFA);

  /// The Custom foot mode's colour.
  static const Color customMode = Color(0xFFF472B6);

  /// The colour Fade, Reverse, Speed, Peel, Multiply, Divide, Sessions and
  /// Tuner share; the band's chip names which.
  static const Color toolMode = Color(0xFF93C5FD);

  /// [mode]'s colour (`Foot modes: the rules`), shown only on the band's
  /// chip, the Mode pedal's cell and its LED. Tracks is white.
  static Color footMode(InteractionMode mode) => switch (mode) {
    InteractionMode.record => ink,
    InteractionMode.mute => play,
    InteractionMode.mixer => mixerMode,
    InteractionMode.fx => fxMode,
    InteractionMode.custom => customMode,
    InteractionMode.fade ||
    InteractionMode.reverse ||
    InteractionMode.speed ||
    InteractionMode.peel ||
    InteractionMode.multiply ||
    InteractionMode.divide ||
    InteractionMode.sessions ||
    InteractionMode.tuner => toolMode,
  };
}
