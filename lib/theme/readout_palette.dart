import 'package:material_ui/material_ui.dart';

/// The 7" readout's colours as the redesign boards draw them (SEG-237,
/// `7-inch readout / Readouts`, `Readout views`, `Setup: readout views`),
/// beside the stage palette's ink, muted text and ground they share.
@immutable
class const ReadoutPalette({
  /// The readout's ground.
  final Color ground = const Color(0xFF050506),

  /// Faint text: track numbers, the bar numbers, the section that is done.
  final Color faint = const Color(0xFF6B6B75),

  /// The bar lines under the wave, and the tuner's line.
  final Color rule = const Color(0xFF26262C),

  /// A view dot that is not on.
  final Color dot = const Color(0xFF3A3A44),

  /// A track tile's ground.
  final Color tile = const Color(0xFF0B0B0E),

  /// A track tile's edge, and a section's.
  final Color tileEdge = const Color(0xFF1E1E24),

  /// The empty part of a loop's bar and a beat still to come.
  final Color well = const Color(0xFF1C1C22),

  /// A beat that has passed.
  final Color beatPast = const Color(0xFF1F3A1F),

  /// The section that sounds.
  final Color sectionNow = const Color(0xFF0F2410),

  /// Playing, and the countdown.
  final Color playing = const Color(0xFF4CDA4A),

  /// Overdubbing, and a tuner reading that is off.
  final Color overdub = const Color(0xFFFFB020),

  /// Recording.
  final Color recording = const Color(0xFFFF3B4E),

  /// Muted, and stopped.
  final Color muted = const Color(0xFF8C8C96),

  /// Empty.
  final Color empty = const Color(0xFF4A4A55),

  /// The tuner's quarter marks.
  final Color tick = const Color(0xFF3A3A42),

  /// A Setup block's ground.
  final Color block = const Color(0xFF08080A),

  /// A Setup block's edge, and the rules between its rows.
  final Color blockEdge = const Color(0xFF1A1A1F),

  /// A switch that is off.
  final Color switchOff = const Color(0xFF26262C),

  /// The selection tick.
  final Color sky = const Color(0xFF38BDF8),

  /// The Mixer mode's colour, for its name and its way out on the Pedals
  /// view and the foot mode take-over, as the stage's mode chip draws it.
  final Color modeMixer = const Color(0xFF2DD4BF),

  /// The FX mode's colour.
  final Color modeFx = const Color(0xFFA78BFA),

  /// The Custom mode's colour.
  final Color modeCustom = const Color(0xFFF472B6),

  /// The tool modes' shared colour (Fade, Reverse, Speed, Peel, Multiply,
  /// Divide, Sessions, Tuner).
  final Color modeTool = const Color(0xFF93C5FD),

  /// A level meter's empty well.
  final Color meterWell = const Color(0xFF15151A),

  /// A pressed control's highlight on the readout setup page.
  final Color pressed = const Color(0x1FF3F4F7),
}) extends ThemeExtension<ReadoutPalette> {
  /// The boards' colours.
  static const standard = ReadoutPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = ReadoutPalette(
    ground: Color(0xFF000000),
    faint: Color(0xFFB4B4B4),
    rule: Color(0xFF6E6E74),
    tile: Color(0xFF000000),
    tileEdge: Color(0xFF6E6E74),
    playing: Color(0xFF6EE77F),
    overdub: Color(0xFFFFC24D),
    recording: Color(0xFFFF5470),
    muted: Color(0xFFC4C4C8),
    empty: Color(0xFF8A8A90),
    tick: Color(0xFF8A8A90),
    block: Color(0xFF000000),
    blockEdge: Color(0xFF6E6E74),
    sky: Color(0xFF7DD8FF),
    modeMixer: Color(0xFF5EEAD4),
    modeFx: Color(0xFFC9B4FF),
    modeCustom: Color(0xFFFFA3D1),
    modeTool: Color(0xFFB8DAFF),
  );

  @override
  ReadoutPalette copyWith() => this;

  @override
  ReadoutPalette lerp(ReadoutPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [ReadoutPalette] of a [BuildContext].
extension ReadoutPaletteX on BuildContext {
  /// The [ReadoutPalette] for this context.
  ReadoutPalette get readoutPalette =>
      Theme.of(this).extension<ReadoutPalette>()!;
}
