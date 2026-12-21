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

  /// The stage under the menu, dimmed to 40%.
  static const Color scrim = Color(0x99050506);

  // The Sound view and the edit panel (SEG-233, `Sound`, `PanelFx`,
  // `PanelMix` and the Effects boards).

  /// Labels and captions a step quieter than [muted].
  static const Color dim = Color(0xFF8C8C96);

  /// The faintest text: an off track chip, a family's count.
  static const Color faint = Color(0xFF6B6B75);

  /// Light grey text on dark controls.
  static const Color soft = Color(0xFFD4D4DA);

  /// A row or a tile's ground.
  static const Color surface = Color(0xFF0D0D10);

  /// A row or a tile's edge.
  static const Color rowEdge = Color(0xFF1A1A1F);

  /// A tile's edge in the edit panel.
  static const Color tileEdge = Color(0xFF26262C);

  /// The well a segmented choice sits in.
  static const Color well = Color(0xFF08080A);

  /// A meter or a value bar's empty track.
  static const Color meterTrack = Color(0xFF1C1C22);

  /// A value bar's fill away from the encoder.
  static const Color bar = Color(0xFF5A5A64);

  /// The dashed edge of an Add cell.
  static const Color dashed = Color(0xFF3A3A42);

  /// The encoder's focus and the selected block.
  static const Color sky = Color(0xFF38BDF8);

  /// The ground under the encoder's focus.
  static const Color skyGround = Color(0xFF08131A);

  /// The encoder ring's empty track.
  static const Color skyTrack = Color(0xFF1E3A4A);

  /// A live level, and the playing state.
  static const Color green = Color(0xFF4CDA4A);

  /// The quiet end of a level bar.
  static const Color greenLow = Color(0xFF2E7D2D);

  /// Overdub, and the loud end of a level bar.
  static const Color amber = Color(0xFFFFB020);

  /// Muted.
  static const Color mutedState = Color(0xFF6B6B75);

  /// The edit panel's ground.
  static const Color panel = Color(0xFF121216);

  /// A popover over the panel.
  static const Color popover = Color(0xFF1A1A20);

  /// A popover's edge.
  static const Color popoverEdge = Color(0xFF33333C);

  /// A divider inside a sheet or a popover.
  static const Color divider = Color(0xFF1E1E24);

  /// A sheet's edge.
  static const Color sheetEdge = Color(0xFF2A2A32);

  /// A list row's edge in the add sheet.
  static const Color listEdge = Color(0xFF22222A);

  /// A toggle's track when off.
  static const Color toggleOff = Color(0xFF2A2A32);

  /// The stage under a sheet, dimmed.
  static const Color sheetScrim = Color(0x9E050506);

  /// Nothing: a fill or border that is off.
  static const Color clear = Color(0x00000000);

  /// The edit panel's fade over the loops, at its top (clear) and where it
  /// meets the panel.
  static const Color panelFadeTop = Color(0x00050506);

  /// See [panelFadeTop].
  static const Color panelFadeBottom = Color(0xB3050506);

  /// The panel's, the sheet's and the lifted block's drop shadow.
  static const Color panelShadow = Color(0xB3000000);

  /// The options popover's drop shadow.
  static const Color popoverShadow = Color(0xBF000000);

  /// A chain block while it is chosen.
  static const Color skyBlock = Color(0xFF13232E);

  /// A saved sound's ⋯ while the sound is not chosen (`FxMySounds`).
  static const Color soundMore = Color(0xFF17171C);

  /// A question over the add sheet: its card (`FxMySoundsDelete`).
  static const Color ask = Color(0xFF16161B);

  /// The shade under a question over the add sheet.
  static const Color askScrim = Color(0x8C050506);

  /// The soft shadow under the rack menu, a saved sound's menu and the
  /// delete question (`FxRackOptions`, `FxMySounds`, `FxMySoundsDelete`):
  /// black at 35%, so it lifts them without a dark band.
  static const Color softShadow = Color(0x59000000);

  /// The empty slot a moving block will drop into.
  static const Color skyWash = Color(0x0F38BDF8);

  /// The glow round a focused tile.
  static const Color skyGlow = Color(0x4038BDF8);

  /// The grey a list row shows while it is pressed.
  static const Color rowPressed = Color(0x1FFFFFFF);
}
