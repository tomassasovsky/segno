import 'package:material_ui/material_ui.dart';

/// Setup's colours as the redesign boards draw them (SEG-234, the `Library
/// and Setup` and `Setup pages` canvas pages, written by
/// `gen_setup_pages.py`). Setup's frame, blocks, options and rows use these
/// values exactly.
@immutable
class const SetupPalette({
  /// The page ground and the band.
  final Color ground = const Color(0xFF050506),

  /// The rule under the band, a block's edge and a row's divider.
  final Color rule = const Color(0xFF1A1A1F),

  /// Primary text.
  final Color ink = const Color(0xFFF3F4F7),

  /// Secondary text: a block's help, a row's value.
  final Color muted = const Color(0xFFA0A0AA),

  /// Quieter text: the home's hint, a chevron.
  final Color dim = const Color(0xFF8C8C96),

  /// An outlined button's label.
  final Color buttonText = const Color(0xFFD4D4DA),

  /// An option's and an outlined button's edge.
  final Color line = const Color(0xFF2E2E36),

  /// A block's ground.
  final Color block = const Color(0xFF08080A),

  /// A pick row's edge (an update package, an interface).
  final Color pickEdge = const Color(0xFF2A2A32),

  /// A tag's ground (IN USE).
  final Color tag = const Color(0xFF1C1C22),

  /// An option's ground.
  final Color option = const Color(0xFF0D0D10),

  /// A chosen option's ground.
  final Color optionChosen = const Color(0xFF17171C),

  /// A slider's track, and the stepper's buttons.
  final Color track = const Color(0xFF15151A),

  /// A slider's filled part.
  final Color trackFill = const Color(0xFF3A3A44),

  /// The chosen loop mode's picture fill, the board's light sky (SetupLoop).
  final Color loopModePicture = const Color(0xFF7DD3FC),

  /// A switch's ground when off.
  final Color switchOff = const Color(0xFF26262C),

  /// A switch's knob when off.
  final Color knobOff = const Color(0xFF6B6B75),

  /// The encoder's focus: a block's edge while a control in it has focus.
  final Color focus = const Color(0xFF38BDF8),

  /// The ring outside the focus edge, the focus at 25%.
  final Color focusRing = const Color(0x4038BDF8),

  /// A home tile's ground, top to bottom.
  final List<Color> tileGround = const [Color(0xFF121217), Color(0xFF0B0B0E)],

  /// A home tile's edge.
  final Color tileEdge = const Color(0xFF222228),

  /// The small captions of a range's ends (MIDI mapping).
  final Color caption = const Color(0xFF6B6B75),

  /// The dashed edge of the Learn row while it listens, and the quiet lines
  /// of the controller drawing.
  final Color outline = const Color(0xFF4A4A55),

  /// A mix value's dot and range (a level, a pan).
  final Color mixValue = const Color(0xFF3B82F6),

  /// An effect's dot and range.
  final Color fxValue = const Color(0xFFC084FC),

  /// The page under an open sheet: the ground at 62 %.
  final Color scrim = const Color(0x9E050506),

  /// My sounds under one of its bottom sheets, dimmed to 72%.
  final Color bottomSheetScrim = const Color(0xB8050506),

  /// A sheet's ground.
  final Color sheet = const Color(0xFF121216),

  /// A sheet's edge.
  final Color sheetEdge = const Color(0xFF2A2A32),

  /// Green: connected, playing, a level.
  final Color green = const Color(0xFF4CDA4A),

  /// Amber: overdub.
  final Color amber = const Color(0xFFFFB020),

  /// Red: recording.
  final Color red = const Color(0xFFFF3B4E),

  /// A tile picture's empty well (the pedal keys' ground, the storage bar).
  final Color artWell = const Color(0xFF121216),

  /// A tile picture's unlit key.
  final Color artKey = const Color(0xFF17171C),

  /// A tile picture's key edge.
  final Color artKeyEdge = const Color(0xFF3A3A42),

  /// A tile picture's faint line.
  final Color artFaint = const Color(0xFF1C1C22),

  /// A tile picture's arrow.
  final Color artArrow = const Color(0xFF5A5A64),

  /// The Loop picture's unplayed ring.
  final Color artRingOff = const Color(0xFF22322A),

  /// The storage bar's sessions and takes.
  final Color storageSessions = const Color(0xFF7DD3FC),

  /// The storage bar's captures.
  final Color storageCaptures = const Color(0xFFA78BFA),

  /// The storage bar's plug-ins.
  final Color storagePlugins = const Color(0xFF2DD4BF),

  /// The storage bar's system and updates (the off knob's grey).
  final Color storageSystem = const Color(0xFF6B6B75),

  /// A Setup sheet's drop shadow.
  final Color sheetShadow = const Color(0xB3000000),

  /// The input meter's good-level band.
  final Color meterBand = const Color(0x294CDA4A),

  /// The input meter's good-level band edges.
  final Color meterBandEdge = const Color(0x804CDA4A),

  /// A pedal cap's ground under its label, in the pedal board drawing.
  final Color capGround = const Color(0xFF0B0B0E),

  /// A character key on the on-screen keyboard (Keyboard boards).
  final Color keyChar = const Color(0xFF24242C),

  /// A modifier key: shift off, delete, 123, the pad's point.
  final Color keyMod = const Color(0xFF17171C),

  /// The keyboard panel's text field ground.
  final Color fieldGround = const Color(0xFF0B0B0E),

  /// The line under the keyboard panel's field.
  final Color faint = const Color(0xFF5A5A64),

  /// The dimmed screen behind the keyboard panel.
  final Color keyboardScrim = const Color(0x8C050506),
}) extends ThemeExtension<SetupPalette> {
  /// The boards' colours.
  static const standard = SetupPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = SetupPalette(
    ground: Color(0xFF000000),
    rule: Color(0xFF6E6E74),
    ink: Color(0xFFFFFFFF),
    muted: Color(0xFFD8D8D8),
    dim: Color(0xFFC4C4C8),
    buttonText: Color(0xFFFFFFFF),
    line: Color(0xFF8A8A90),
    block: Color(0xFF000000),
    pickEdge: Color(0xFF8A8A90),
    option: Color(0xFF0A0A0B),
    trackFill: Color(0xFF6E6E74),
    knobOff: Color(0xFFB4B4B4),
    focus: Color(0xFF7DD8FF),
    tileEdge: Color(0xFF6E6E74),
    caption: Color(0xFFB4B4B4),
    outline: Color(0xFF8A8A90),
    mixValue: Color(0xFF7FB0FF),
    fxValue: Color(0xFFD6ADFF),
    sheet: Color(0xFF0A0A0B),
    sheetEdge: Color(0xFF8A8A90),
    green: Color(0xFF6EE77F),
    amber: Color(0xFFFFC24D),
    red: Color(0xFFFF5470),
    storageCaptures: Color(0xFFC9B4FF),
    storagePlugins: Color(0xFF5EEAD4),
    storageSystem: Color(0xFFB4B4B4),
    capGround: Color(0xFF000000),
    fieldGround: Color(0xFF000000),
    faint: Color(0xFFA8A8AC),
  );

  @override
  SetupPalette copyWith() => this;

  @override
  SetupPalette lerp(SetupPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [SetupPalette] of a [BuildContext].
extension SetupPaletteX on BuildContext {
  /// The [SetupPalette] for this context.
  SetupPalette get setupPalette => Theme.of(this).extension<SetupPalette>()!;
}
