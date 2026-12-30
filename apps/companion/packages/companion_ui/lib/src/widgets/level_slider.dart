import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/theme/companion_scale.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:material_ui/material_ui.dart';

/// A slider as large as a finger needs: its name and its value lie over its
/// line, and the whole block turns it.
class LevelSlider extends StatelessWidget {
  /// Creates a [LevelSlider].
  const new({
    required this.label,
    required this.text,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
    this.textAt,
    this.color,
    this.fromMiddle = false,
    this.small = false,
    this.onStart,
    this.onEnd,
    this.resetValue,
    this.steps,
    super.key,
  });

  /// Its name, over the line.
  final String label;

  /// What a screen reader calls it, when [label] alone does not say whose it
  /// is.
  final String? semanticLabel;

  /// The value as it is written.
  final String text;

  /// What another value would be written as, for a screen reader.
  final String Function(double value)? textAt;

  /// Where it is, 0 to 1.
  final double value;

  /// The colour of its line. White when null, and blue then while it is held.
  final Color? color;

  /// Whether the line starts in the middle.
  final bool fromMiddle;

  /// Whether it is the small one under a pedal.
  final bool small;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture turned it to this value. Null when it cannot be turned now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  /// What a double tap sets it to.
  final double? resetValue;

  /// The choices it stops at, evenly from 0 to 1.
  final int? steps;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final type = context.type;
    return CompanionDrag(
      axis: Axis.horizontal,
      value: value,
      label: semanticLabel ?? label,
      text: text,
      textAt: textAt,
      onStart: onStart,
      onChanged: onChanged,
      onEnd: onEnd,
      resetValue: resetValue,
      steps: steps,
      builder: (context, {required held}) => _Track(
        minHeight: scale(small ? 44 : 56),
        bottom: scale(small ? 3 : 5),
        value: value,
        from: fromMiddle ? .5 : 0,
        color: color ?? (held ? colors.focus : colors.ink),
        over: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            spacing: scale(small ? 6 : 10),
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: (small ? type.small : type.label).copyWith(
                        color: colors.sub,
                      ),
                    ),
                  ),
                ),
              ),
              Text(
                text,
                style: type.value.copyWith(fontSize: small ? scale(14) : null),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where a track or an input lies between left and right.
class PanSlider extends StatelessWidget {
  /// Creates a [PanSlider].
  const new({
    required this.label,
    required this.text,
    required this.pan,
    required this.onChanged,
    this.textAt,
    this.onStart,
    this.onEnd,
    super.key,
  });

  /// What a screen reader calls it.
  final String label;

  /// The place as it is written, such as “L32”.
  final String text;

  /// What another place would be written as, for a screen reader.
  final String Function(double pan)? textAt;

  /// From -1, left, to 1, right.
  final double pan;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture moved it here. Null when it cannot be moved now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  static double _panAt(double value) => value * 2 - 1;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final value = (pan + 1) / 2;
    return CompanionDrag(
      axis: Axis.horizontal,
      value: value,
      label: label,
      text: text,
      textAt: textAt == null ? null : (value) => textAt!(_panAt(value)),
      onStart: onStart,
      onChanged: onChanged == null
          ? null
          : (value) => onChanged!(_panAt(value)),
      onEnd: onEnd,
      resetValue: .5,
      // The middle holds the finger a little.
      snap: (value) => (value - .5).abs() < .04 ? .5 : value,
      builder: (context, {required held}) => _Track(
        minHeight: scale(46),
        bottom: scale(5),
        value: value,
        from: .5,
        color: colors.sub,
        over: Center(
          heightFactor: 1,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              text,
              style: context.type.small.copyWith(color: colors.sub),
            ),
          ),
        ),
      ),
    );
  }
}

/// The line of a slider with its dot, and what is written [over] it.
class const _Track({
  required final double minHeight,
  required final double bottom,
  required final double value,
  required final double from,
  required final Color color,
  required final Widget over,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: IntrinsicHeight(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            over,
            Padding(
              padding: EdgeInsets.only(bottom: bottom),
              child: CustomPaint(
                size: Size(double.infinity, scale(18)),
                painter: _TrackPainter(
                  value: value,
                  from: from,
                  color: color,
                  rail: colors.rail,
                  thumb: colors.ink,
                  scale: scale,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class const _TrackPainter({
  required final double value,
  required final double from,
  required final Color color,
  required final Color rail,
  required final Color thumb,
  required final CompanionScale scale,
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.height / 2;
    final middle = size.height / 2;
    final half = scale(3);
    final corner = Radius.circular(scale(4));
    void line(double left, double right, Color color) => canvas.drawRRect(
      RRect.fromLTRBR(left, middle - half, right, middle + half, corner),
      Paint()..color = color,
    );
    line(0, size.width, rail);
    final a = from * size.width;
    final b = value * size.width;
    line(a < b ? a : b, a < b ? b : a, color);

    final center = Offset(radius + value * (size.width - radius * 2), middle);
    canvas
      ..drawCircle(
        center.translate(0, 1),
        radius,
        Paint()
          ..color = const Color(0x99000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      )
      ..drawCircle(center, radius, Paint()..color = thumb);
  }

  @override
  bool shouldRepaint(_TrackPainter oldDelegate) =>
      value != oldDelegate.value ||
      from != oldDelegate.from ||
      color != oldDelegate.color ||
      scale.factor != oldDelegate.scale.factor;
}
