import 'package:equatable/equatable.dart';

/// A point in a screen's normalized coordinates: `(0, 0)` is the top-left
/// corner and `(1, 1)` the bottom-right.
typedef TouchPoint = ({double x, double y});

/// libinput's touch calibration matrix: the first two rows of a 3x3 affine
/// transform, row-major, mapping a touchscreen's normalized device coordinates
/// onto the screen's normalized coordinates.
///
/// ```text
/// | a b c |   | x |
/// | d e f | * | y |
/// | 0 0 1 |   | 1 |
/// ```
class TouchMatrix extends Equatable {
  /// Creates a [TouchMatrix] from its six coefficients.
  const new(this.a, this.b, this.c, this.d, this.e, this.f);

  /// The matrix libinput uses when none is set.
  static const identity = TouchMatrix(1, 0, 0, 0, 1, 0);

  /// Parses the helper's form, six numbers separated by spaces; `null` when
  /// [text] is not exactly that.
  static TouchMatrix? tryParse(String text) {
    final parts = text.trim().split(RegExp(r'\s+'));
    if (parts.length != 6) return null;
    final values = parts.map(double.tryParse).toList();
    if (values.any((v) => v == null || !v.isFinite)) return null;
    return TouchMatrix(
      values[0]!,
      values[1]!,
      values[2]!,
      values[3]!,
      values[4]!,
      values[5]!,
    );
  }

  /// First row: x' = a·x + b·y + c.
  final double a;

  /// First row.
  final double b;

  /// First row.
  final double c;

  /// Second row: y' = d·x + e·y + f.
  final double d;

  /// Second row.
  final double e;

  /// Second row.
  final double f;

  /// Where this matrix maps [point].
  TouchPoint map(TouchPoint point) =>
      (x: a * point.x + b * point.y + c, y: d * point.x + e * point.y + f);

  /// The matrix that applies [inner] first and this matrix after it.
  TouchMatrix after(TouchMatrix inner) => TouchMatrix(
    a * inner.a + b * inner.d,
    a * inner.b + b * inner.e,
    a * inner.c + b * inner.f + c,
    d * inner.a + e * inner.d,
    d * inner.b + e * inner.e,
    d * inner.c + e * inner.f + f,
  );

  /// The helper's form: six numbers separated by spaces.
  String toArgument() => [a, b, c, d, e, f].map(_format).join(' ');

  static String _format(double v) {
    // Six decimals is far below a pixel on either panel, and keeps the udev
    // rule readable.
    final text = v.toStringAsFixed(6);
    return text == '-0.000000' ? '0.000000' : text;
  }

  @override
  List<Object> get props => [a, b, c, d, e, f];

  @override
  String toString() => 'TouchMatrix(${toArgument()})';
}
