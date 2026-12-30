import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/stage_palette.dart';

/// The colours the tempo, backing and performance boards add to
/// [StagePalette] (SEG-232, `Tempo, click and backing`, `Performance
/// recording`): the panels' buttons and choices, the band's pills and the
/// count-in.
@immutable
class const StagePanelPalette({
  /// A section's heading and a row that cannot play.
  final Color faint = const Color(0xFF5A5A64),

  /// A panel button's fill, and a slider's empty track.
  final Color button = const Color(0xFF24242C),

  /// The ground under a row of choices.
  final Color choices = const Color(0xFF17171C),

  /// The rule above a panel's foot.
  final Color rule = const Color(0xFF1E1E24),

  /// The loaded backing row's fill.
  final Color loadedRow = const Color(0xFF1C1C22),

  /// The loaded backing row's edge, and a pill's edge in the band.
  final Color pillEdge = const Color(0xFF3A3A44),

  /// How far the backing has played, under its pill.
  final Color backingFill = const Color(0xFF22222A),

  /// How far a recording has been saved, under its pill.
  final Color savingFill = const Color(0xFF2A2A32),

  /// The REC timer's ground: the record red at 10%.
  final Color recTint = const Color(0x1AFF3B4E),

  /// A count-in beat still to come.
  final Color beatEdge = const Color(0xFF4A4A55),

  /// The count-in's own ground in a track's column.
  final Color countInGround = const Color(0xFF08080A),

  /// Text on a white control.
  final Color onInk = const Color(0xFF050506),

  /// The knob's shadow.
  final Color knobShadow = const Color(0x80000000),
}) extends ThemeExtension<StagePanelPalette> {
  /// The boards' colours.
  static const standard = StagePanelPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = StagePanelPalette(
    faint: Color(0xFFA8A8AC),
    rule: Color(0xFF6E6E74),
    pillEdge: Color(0xFF8A8A90),
    beatEdge: Color(0xFF8A8A90),
    countInGround: Color(0xFF000000),
    onInk: Color(0xFF000000),
  );

  @override
  StagePanelPalette copyWith() => this;

  @override
  StagePanelPalette lerp(StagePanelPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [StagePanelPalette] of a [BuildContext].
extension StagePanelPaletteX on BuildContext {
  /// The [StagePanelPalette] for this context.
  StagePanelPalette get stagePanelPalette =>
      Theme.of(this).extension<StagePanelPalette>()!;
}
