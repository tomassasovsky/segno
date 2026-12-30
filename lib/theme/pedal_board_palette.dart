import 'package:material_ui/material_ui.dart';

/// The colours the External pedals and Custom setup boards add to
/// `StagePalette` (SEG-238 part 11c): the setup sheets, the pedal
/// pictures, the value dots and the floor plate.
@immutable
class const PedalBoardPalette({
  /// A setup sheet's ground.
  final Color sheet = const Color(0xFF121216),

  /// A setup sheet's edge.
  final Color sheetEdge = const Color(0xFF2A2A32),

  /// The line under a sheet row.
  final Color sheetRule = const Color(0xFF1E1E24),

  /// The "what was found" strip on the last sheet.
  final Color found = const Color(0xFF1A1A20),

  /// The faint small-caps tags (PRESS, HOLD, HEEL, TOE).
  final Color faint = const Color(0xFF6B6B75),

  /// The pictures' secondary strokes (grip, inner rings).
  final Color stroke = const Color(0xFF4A4A55),

  /// The pedal picture's ground: light at the middle, dark at the edge.
  final Color pictureMiddle = const Color(0xFF17171C),
  final Color pictureEdge = const Color(0xFF08080A),

  /// The ground of a value's heel-to-toe range.
  final Color rangeGround = const Color(0xFF1C1C22),

  /// The dot of a switch that is not pressed.
  final Color dotOff = const Color(0xFF2A2A32),

  /// A mix value's dot and range (a level, a pan).
  final Color mixValue = const Color(0xFF3B82F6),

  /// An effect parameter's dot and range.
  final Color fxValue = const Color(0xFFC084FC),

  /// The dim over the page behind the action chooser.
  final Color chooserScrim = const Color(0xB3050506),

  /// The action chooser's shadow.
  final Color chooserShadow = const Color(0xB3000000),

  /// A floor pedal's tile, and the tile picked.
  final Color pedal = const Color(0xFF0D0D10),
  final Color pedalPicked = const Color(0xFF17171C),

  /// A locked pedal's dashed edge.
  final Color pedalLockedEdge = const Color(0xFF26262E),

  /// The ring around the picked pedal.
  final Color pedalPickedGlow = const Color(0x2EF3F4F7),

  /// The Bank A / Bank B switch's ground.
  final Color segment = const Color(0xFF121216),

  /// The light bar on each floor pedal, as the Custom board draws them.
  final Color recPlay = const Color(0xFFFB7185),
  final Color stop = const Color(0xFFF3F4F7),
  final Color undo = const Color(0xFFA3E635),
  final List<Color> tracks = const [
    Color(0xFF3B82F6),
    Color(0xFFE879F9),
    Color(0xFFFACC15),
    Color(0xFF22D3EE),
  ],
}) extends ThemeExtension<PedalBoardPalette> {
  /// The boards' colours.
  static const standard = PedalBoardPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = PedalBoardPalette(
    sheet: Color(0xFF0A0A0B),
    sheetEdge: Color(0xFF8A8A90),
    sheetRule: Color(0xFF6E6E74),
    faint: Color(0xFFB4B4B4),
    stroke: Color(0xFF8A8A90),
    mixValue: Color(0xFF7FB0FF),
    fxValue: Color(0xFFD6ADFF),
    pedal: Color(0xFF0A0A0B),
    pedalLockedEdge: Color(0xFF8A8A90),
    stop: Color(0xFFFFFFFF),
  );

  @override
  PedalBoardPalette copyWith() => this;

  @override
  PedalBoardPalette lerp(PedalBoardPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [PedalBoardPalette] of a [BuildContext].
extension PedalBoardPaletteX on BuildContext {
  /// The [PedalBoardPalette] for this context.
  PedalBoardPalette get pedalBoardPalette =>
      Theme.of(this).extension<PedalBoardPalette>()!;
}
