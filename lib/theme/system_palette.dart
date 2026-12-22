import 'package:material_ui/material_ui.dart';

/// The colours the redesign's System screens, Audio interface boards and
/// Setup pages draw that the stage chrome (`StagePalette`) does not
/// (SEG-236). Everything else comes from `StagePalette`.
abstract final class SystemPalette {
  /// A sheet's ground.
  static const Color sheet = Color(0xFF121216);

  /// A sheet's edge, a secondary button's edge, an idle ring.
  static const Color line = Color(0xFF2A2A32);

  /// Text that is still ahead, small print.
  static const Color faint = Color(0xFF6B6B75);

  /// A secondary button's label, an unselected choice's label.
  static const Color buttonInk = Color(0xFFD4D4DA);

  /// The ground of the page under a sheet, of a full-screen face.
  static const Color ground = Color(0xFF050506);

  /// The part of a panel the console's metal covers.
  static const Color covered = Color(0xFF000000);

  /// The stage or page under a sheet, dimmed to 62%.
  static const Color scrim = Color(0x9E050506);

  /// A sheet's shadow.
  static const Color shadow = Color(0xB3000000);

  /// Connected, saved, safe.
  static const Color green = Color(0xFF4CDA4A);

  /// A setting the interface did not take.
  static const Color amber = Color(0xFFF5A524);

  /// The test step's dots, a focused block's edge.
  static const Color sky = Color(0xFF38BDF8);

  /// The button that deletes something, and a row that does.
  static const Color destructive = Color(0xFFE5484D);

  /// A label on [destructive].
  static const Color onDestructive = Color(0xFFFFFFFF);

  /// A bar's track, a tag's ground.
  static const Color track = Color(0xFF1C1C22);

  /// A selected row's fill.
  static const Color selected = Color(0xFF17171C);

  /// A Setup block's ground.
  static const Color block = Color(0xFF08080A);

  /// A Setup block's edge, the rule under a page's header, a row's rule.
  static const Color blockEdge = Color(0xFF1A1A1F);

  /// An unselected choice's edge.
  static const Color choiceEdge = Color(0xFF2E2E36);

  /// An unselected choice's fill.
  static const Color choice = Color(0xFF0D0D10);

  /// The rule between the rows of a sheet's list.
  static const Color sheetRule = Color(0xFF22222A);

  /// A drawing's panel.
  static const Color panel = Color(0xFF15151A);

  /// A drawing's edge.
  static const Color panelEdge = Color(0xFF3A3A44);
}
