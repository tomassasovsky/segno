import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Setup › Appearance › Text size › Large (SEG-229): the small text grows,
/// the big text keeps the sizes the boards draw.
///
/// Small text is any font size under [limit], the size of a console row's
/// text: captions, labels, notes, subtitles and secondary lines. It grows by
/// [factor], up to [limit], so it never outgrows the rows it sits under.
/// Text at [limit] and above (the rows, the stage's readouts, tempo, track
/// names, the values on tiles) is drawn at its own size.
///
/// The rule runs before [base], the platform's own scaling.
@immutable
final class SmallTextScaler extends TextScaler {
  /// Creates a [SmallTextScaler] over [base].
  const new({this.base = TextScaler.noScaling});

  /// The console row's text size: small text is under it, and grows up to it.
  static const double limit = 24;

  /// How much small text grows.
  static const double factor = 1.2;

  /// The platform's scaling, applied after the rule.
  final TextScaler base;

  /// [fontSize] as Large draws it, before [base].
  static double enlarge(double fontSize) =>
      fontSize < limit ? math.min(fontSize * factor, limit) : fontSize;

  @override
  double scale(double fontSize) => base.scale(enlarge(fontSize));

  /// The largest factor the rule applies, over [base]'s.
  ///
  /// `MediaQueryData` compares scalers by this factor, so it must differ
  /// from [base]'s: otherwise a change of Text size rebuilds no text.
  @override
  @Deprecated(
    'Use of textScaleFactor was deprecated in favor of scale; '
    'a SmallTextScaler has no single factor.',
  )
  double get textScaleFactor => base.textScaleFactor * factor;

  @override
  bool operator ==(Object other) =>
      other is SmallTextScaler && other.base == base;

  @override
  int get hashCode => Object.hash(SmallTextScaler, base);

  @override
  String toString() => 'SmallTextScaler($base)';
}
