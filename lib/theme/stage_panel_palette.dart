import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/stage_palette.dart';

/// The colours the tempo, backing and performance boards add to
/// [StagePalette] (SEG-232, `Tempo, click and backing`, `Performance
/// recording`): the panels' buttons and choices, the band's pills and the
/// count-in.
abstract final class StagePanelPalette {
  /// A section's heading and a row that cannot play.
  static const Color faint = Color(0xFF5A5A64);

  /// A panel button's fill, and a slider's empty track.
  static const Color button = Color(0xFF24242C);

  /// The ground under a row of choices.
  static const Color choices = Color(0xFF17171C);

  /// The rule above a panel's foot.
  static const Color rule = Color(0xFF1E1E24);

  /// The loaded backing row's fill.
  static const Color loadedRow = Color(0xFF1C1C22);

  /// The loaded backing row's edge, and a pill's edge in the band.
  static const Color pillEdge = Color(0xFF3A3A44);

  /// How far the backing has played, under its pill.
  static const Color backingFill = Color(0xFF22222A);

  /// How far a recording has been saved, under its pill.
  static const Color savingFill = Color(0xFF2A2A32);

  /// The REC timer's ground: the record red at 10%.
  static const Color recTint = Color(0x1AFF3B4E);

  /// A count-in beat still to come.
  static const Color beatEdge = Color(0xFF4A4A55);

  /// The count-in's own ground in a track's column.
  static const Color countInGround = Color(0xFF08080A);

  /// Text on a white control.
  static const Color onInk = Color(0xFF050506);

  /// The knob's shadow.
  static const Color knobShadow = Color(0x80000000);
}
