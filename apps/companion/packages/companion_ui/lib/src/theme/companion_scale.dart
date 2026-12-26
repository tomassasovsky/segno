import 'package:material_ui/material_ui.dart';

/// How much larger the design is drawn on a large screen. Sizes of the design
/// go through it. Hairlines, the gaps of a grid and the bars of a waveform do
/// not: they stay as they are.
class CompanionScale extends ThemeExtension<CompanionScale> {
  /// Creates a [CompanionScale].
  const new(this.factor);

  /// The scale of a screen that is [width] wide.
  factory forWidth(double width) =>
      CompanionScale((width * .01 + 4).clamp(16, 20) / 16);

  /// 1 on a phone and a small tablet, 1.25 at most.
  final double factor;

  /// A size of the design on this screen.
  double call(double size) => size * factor;

  @override
  CompanionScale copyWith({double? factor}) =>
      CompanionScale(factor ?? this.factor);

  @override
  CompanionScale lerp(CompanionScale? other, double t) =>
      other == null || t < .5 ? this : other;
}
