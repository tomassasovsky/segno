import 'package:companion_ui/src/theme/companion_scale.dart';
import 'package:material_ui/material_ui.dart';

/// The distances and the corners of the design.
class CompanionSpacing extends ThemeExtension<CompanionSpacing> {
  /// The distances at [scale].
  new(CompanionScale scale)
    : page = scale(24),
      pagePhone = scale(12),
      dialog = scale(24),
      dialogPhone = scale(16),
      gap = scale(8),
      dockCorner = scale(20),
      dialogCorner = scale(22),
      tileCorner = scale(12),
      faderCorner = scale(9),
      squareCorner = scale(8),
      pill = scale(30);

  /// From the side of a wide screen to its content.
  final double page;

  /// From the side of a phone to its content.
  final double pagePhone;

  /// From the side of a dialog to its content.
  final double dialog;

  /// From the side of a dialog on a phone to its content.
  final double dialogPhone;

  /// Between two things that belong together.
  final double gap;

  /// The corner of a dock.
  final double dockCorner;

  /// The corner of a dialog.
  final double dialogCorner;

  /// The corner of a tile, a row and a track's column.
  final double tileCorner;

  /// The corner of a fader.
  final double faderCorner;

  /// The corner of a square of a grid.
  final double squareCorner;

  /// The corner of a button.
  final double pill;

  // One look: only the scale differs, and that makes a new set.
  @override
  CompanionSpacing copyWith() => this;

  @override
  CompanionSpacing lerp(CompanionSpacing? other, double t) =>
      other == null || t < .5 ? this : other;
}
