import 'package:material_ui/material_ui.dart';

/// The colours the External pedals and Custom setup boards add to
/// `StagePalette` (SEG-238 part 11c): the setup sheets, the pedal
/// pictures, the value dots and the floor plate.
abstract final class PedalBoardPalette {
  /// A setup sheet's ground.
  static const Color sheet = Color(0xFF121216);

  /// A setup sheet's edge.
  static const Color sheetEdge = Color(0xFF2A2A32);

  /// The line under a sheet row.
  static const Color sheetRule = Color(0xFF1E1E24);

  /// The "what was found" strip on the last sheet.
  static const Color found = Color(0xFF1A1A20);

  /// The faint small-caps tags (PRESS, HOLD, HEEL, TOE).
  static const Color faint = Color(0xFF6B6B75);

  /// The pictures' secondary strokes (grip, inner rings).
  static const Color stroke = Color(0xFF4A4A55);

  /// The pedal picture's ground: light at the middle, dark at the edge.
  static const Color pictureMiddle = Color(0xFF17171C);
  static const Color pictureEdge = Color(0xFF08080A);

  /// The ground of a value's heel-to-toe range.
  static const Color rangeGround = Color(0xFF1C1C22);

  /// The dot of a switch that is not pressed.
  static const Color dotOff = Color(0xFF2A2A32);

  /// A mix value's dot and range (a level, a pan).
  static const Color mixValue = Color(0xFF3B82F6);

  /// An effect parameter's dot and range.
  static const Color fxValue = Color(0xFFC084FC);

  /// The dim over the page behind the action chooser.
  static const Color chooserScrim = Color(0xB3050506);

  /// The action chooser's shadow.
  static const Color chooserShadow = Color(0xB3000000);

  /// A floor pedal's tile, and the tile picked.
  static const Color pedal = Color(0xFF0D0D10);
  static const Color pedalPicked = Color(0xFF17171C);

  /// A locked pedal's dashed edge.
  static const Color pedalLockedEdge = Color(0xFF26262E);

  /// The ring around the picked pedal.
  static const Color pedalPickedGlow = Color(0x2EF3F4F7);

  /// The Bank A / Bank B switch's ground.
  static const Color segment = Color(0xFF121216);

  /// The light bar on each floor pedal, as the Custom board draws them.
  static const Color recPlay = Color(0xFFFB7185);
  static const Color stop = Color(0xFFF3F4F7);
  static const Color undo = Color(0xFFA3E635);
  static const List<Color> tracks = [
    Color(0xFF3B82F6),
    Color(0xFFE879F9),
    Color(0xFFFACC15),
    Color(0xFF22D3EE),
  ];
}
