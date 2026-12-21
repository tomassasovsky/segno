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

  /// A track's message over its meter (`Stage notices`).
  static const Color noticeGround = Color(0xFF08080A);

  /// A band message's action edge.
  static const Color noticeEdge = Color(0xFF3A3A44);

  /// The band under a critical message: [record] at 16%.
  static const Color criticalTint = Color(0x29FF3B4E);

  /// A critical message's action edge: [record] at 70%.
  static const Color criticalEdge = Color(0xB3FF3B4E);

  /// The sheet's shadow.
  static const Color shadow = Color(0x99000000);

  /// The lock's hint.
  static const Color toast = Color(0xFF17171C);

  /// The fill of the hold that unlocks.
  static const Color hold = Color(0xFF38BDF8);

  /// The stage under the menu, dimmed to 40%.
  static const Color scrim = Color(0x99050506);
}
