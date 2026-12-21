import 'package:material_ui/material_ui.dart';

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

  /// The blue that marks what sounds: the Listening tag and a played
  /// range's cells.
  static const Color accent = Color(0xFF38BDF8);

  /// The stage under the menu, dimmed to 40%.
  static const Color scrim = Color(0x99050506);

  // The Setup-style pages of the redesign (SEG-238: Instruments, Choose a
  // sound, Played by), drawn with the boards' shared page parts.

  /// A page block's ground.
  static const Color block = Color(0xFF08080A);

  /// Quieter text: a chevron, a dimmed row.
  static const Color dim = Color(0xFF8C8C96);

  /// An outlined button's label.
  static const Color buttonInk = Color(0xFFD4D4DA);

  /// A slider's filled part.
  static const Color sliderFill = Color(0xFF3A3A44);

  /// Sounding: the dot beside what is playing.
  static const Color live = Color(0xFF4CDA4A);

  /// A focused block's glow: the sky at 25%.
  static const Color focusGlow = Color(0x4038BDF8);

  /// A white key.
  static const Color keyWhite = Color(0xFFE8E8EC);

  /// A key's C label.
  static const Color keyLabel = Color(0xFF6B6B75);

  /// A small tag's ground (`IN USE`, `MIDI`).
  static const Color tag = Color(0xFF1C1C22);

  /// An off switch's ground.
  static const Color toggleOff = Color(0xFF26262C);

  /// A note-range cell outside the range.
  static const Color rangeOff = Color(0xFF2A2A32);

  /// Choose a sound's picked-sound panel.
  static const Color detail = Color(0xFF0B0B0E);

  /// The picked-sound panel's edge.
  static const Color detailEdge = Color(0xFF1E1E24);

  /// A sheet over the editor (InstrModulate).
  static const Color popup = Color(0xFF16161B);

  /// That sheet's edge.
  static const Color popupEdge = Color(0xFF33333C);

  /// The page under that sheet, dimmed to 45%.
  static const Color popupScrim = Color(0x73050506);

  /// That sheet's shadow.
  static const Color popupShadow = Color(0xBF000000);

  /// How far modulation sweeps a control, on its bar: the sky at 28%.
  static const Color modBand = Color(0x4738BDF8);

  /// A full page keyboard's black keys.
  static const Color pageKeyBlack = Color(0xFF141418);

  /// The instrument editor's page under its header.
  static const Color editor = Color(0xFF0E0E12);

  /// The fill of the control the encoder turns.
  static const Color focusFill = Color(0xFF08131A);

  /// The encoder ring's track.
  static const Color focusTrack = Color(0xFF1E3A4A);

  /// A control's bar while another control is turned.
  static const Color barIdle = Color(0xFF5A5A64);

  /// A drawing's base line.
  static const Color drawRule = Color(0xFF22222A);

  /// The area under an envelope's line.
  static const Color drawFill = Color(0x1A38BDF8);

  /// A dashed add row's edge.
  static const Color addEdge = Color(0xFF3A3A42);
}
