import 'package:material_ui/material_ui.dart';

/// The colours the redesign's System screens, Audio interface boards and
/// Setup pages draw that the stage chrome (`StagePalette`) does not
/// (SEG-236). Everything else comes from `StagePalette`.
@immutable
class const SystemPalette({
  /// A sheet's ground.
  final Color sheet = const Color(0xFF121216),

  /// A sheet's edge, a secondary button's edge, an idle ring.
  final Color line = const Color(0xFF2A2A32),

  /// Text that is still ahead, small print.
  final Color faint = const Color(0xFF6B6B75),

  /// A secondary button's label, an unselected choice's label.
  final Color buttonInk = const Color(0xFFD4D4DA),

  /// The ground of the page under a sheet, of a full-screen face.
  final Color ground = const Color(0xFF050506),

  /// The part of a panel the console's metal covers.
  final Color covered = const Color(0xFF000000),

  /// The stage or page under a sheet, dimmed to 62%.
  final Color scrim = const Color(0x9E050506),

  /// A sheet's shadow.
  final Color shadow = const Color(0xB3000000),

  /// Connected, saved, safe.
  final Color green = const Color(0xFF4CDA4A),

  /// A setting the interface did not take.
  final Color amber = const Color(0xFFF5A524),

  /// The test step's dots, a focused block's edge.
  final Color sky = const Color(0xFF38BDF8),

  /// The button that deletes something.
  final Color destructive = const Color(0xFFE5484D),

  /// The words of a row that deletes something.
  final Color destructiveInk = const Color(0xFFE5484D),

  /// A label on [destructive].
  final Color onDestructive = const Color(0xFFFFFFFF),

  /// A bar's track, a tag's ground.
  final Color track = const Color(0xFF1C1C22),

  /// A selected row's fill.
  final Color selected = const Color(0xFF17171C),

  /// A Setup block's ground.
  final Color block = const Color(0xFF08080A),

  /// A Setup block's edge, the rule under a page's header, a row's rule.
  final Color blockEdge = const Color(0xFF1A1A1F),

  /// An unselected choice's edge.
  final Color choiceEdge = const Color(0xFF2E2E36),

  /// An unselected choice's fill.
  final Color choice = const Color(0xFF0D0D10),

  /// The rule between the rows of a sheet's list.
  final Color sheetRule = const Color(0xFF22222A),

  /// A drawing's panel.
  final Color panel = const Color(0xFF15151A),

  /// A drawing's edge.
  final Color panelEdge = const Color(0xFF3A3A44),
}) extends ThemeExtension<SystemPalette> {
  /// The boards' colours.
  static const standard = SystemPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = SystemPalette(
    sheet: Color(0xFF0A0A0B),
    line: Color(0xFF8A8A90),
    faint: Color(0xFFB4B4B4),
    buttonInk: Color(0xFFFFFFFF),
    ground: Color(0xFF000000),
    green: Color(0xFF6EE77F),
    amber: Color(0xFFFFC24D),
    sky: Color(0xFF7DD8FF),
    destructive: Color(0xFFD92D33),
    destructiveInk: Color(0xFFFF7A7E),
    block: Color(0xFF000000),
    blockEdge: Color(0xFF6E6E74),
    choiceEdge: Color(0xFF8A8A90),
    choice: Color(0xFF0A0A0B),
    sheetRule: Color(0xFF6E6E74),
    panelEdge: Color(0xFF8A8A90),
  );

  @override
  SystemPalette copyWith() => this;

  @override
  SystemPalette lerp(SystemPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [SystemPalette] of a [BuildContext].
extension SystemPaletteX on BuildContext {
  /// The [SystemPalette] for this context.
  SystemPalette get systemPalette => Theme.of(this).extension<SystemPalette>()!;
}
