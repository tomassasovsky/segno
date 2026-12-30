import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:companion_ui/src/widgets/slider_paint.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The flat block of a slider or a fader, with a white edge at its value. The
/// loop runs through the edge, when the slider has one to show.
class SliderBlock extends StatelessWidget {
  /// Creates a [SliderBlock].
  const new({
    required this.motion,
    required this.axis,
    required this.color,
    this.fromMiddle = false,
    this.markAt,
    super.key,
  });

  /// How it stands.
  final SliderMotion motion;

  /// Whether it lies or stands.
  final Axis axis;

  /// The colour of the fill.
  final Color color;

  /// Whether it is filled from the middle.
  final bool fromMiddle;

  /// Where a thin line lies across it, 0 to 1. Null without one.
  final double? markAt;

  @override
  Widget build(BuildContext context) => SliderPaint(
    painter: _BlockPainter(
      motion: motion,
      look: context.sliderLook,
      color: color,
      axis: axis,
      fromMiddle: fromMiddle,
      markAt: markAt,
    ),
  );
}

class _BlockPainter extends SliderPainter {
  new({
    required super.motion,
    required super.look,
    required super.color,
    required this.axis,
    required this.fromMiddle,
    required this.markAt,
  });

  final Axis axis;
  final bool fromMiddle;
  final double? markAt;

  bool get _stands => axis == Axis.vertical;

  /// From the end where the value is 0 to the other, and across that.
  double _length = 0;
  double _across = 0;
  RRect _shape = RRect.zero;

  /// How far the light goes behind the edge, and past it.
  double _reach = 0;
  double _spill = 0;

  final Paint _plain = Paint();
  final Paint _glow = Paint();
  final Paint _past = Paint();
  final Paint _bars = Paint()..style = PaintingStyle.stroke;
  Float32List _lines = Float32List(0);

  @override
  void prepare(Size size) {
    _length = _stands ? size.height : size.width;
    _across = _stands ? size.width : size.height;
    _shape = RRect.fromLTRBR(
      0,
      0,
      _length,
      _across,
      Radius.circular(look.corner),
    );
    _reach = _length * (_stands ? look.faderGlowReach : look.glowReach);
    _spill = _stands ? look.faderSpill : look.spill;
    _glow.shader = _fade(_reach);
    _past.shader = _fade(_spill);
    _bars
      ..strokeWidth = look.bar
      ..shader = _barLight();
    _lines = Float32List((look.bars + 2) * 4);
  }

  /// The colour at 0 that is gone at [to].
  ui.Shader _fade(double to) => ui.Gradient.linear(
    Offset.zero,
    Offset(math.max(to, 1), 0),
    [color, color.withValues(alpha: 0)],
  );

  /// Dim ahead of the edge, which is at 0, and dark behind it.
  ui.Shader _barLight() {
    const steps = 12;
    // Closer together near the edge, where it changes most.
    double behind(int step) => _length * math.pow(step / steps, 2);
    final dim = color.withValues(alpha: look.barAhead);
    return ui.Gradient.linear(
      Offset(-_length, 0),
      Offset(_length, 0),
      [
        for (var step = steps; step >= 0; step--)
          const Color(0xFF000000).withValues(
            alpha: look.barBehind + look.barNear * _near(behind(step)),
          ),
        dim,
        dim,
      ],
      [
        for (var step = steps; step >= 0; step--)
          (_length - behind(step)) / (2 * _length),
        .5,
        1,
      ],
    );
  }

  /// 1 at the edge, and less the further [behind] it.
  double _near(double behind) => math.exp(-behind / look.barReach);

  @override
  void draw(Canvas canvas) {
    if (_length <= 0) return;
    final at = clampDouble(motion.value * _length, 0, _length);
    final from = fromMiddle ? _length / 2 : 0.0;
    final glow = motion.glow;
    canvas.save();
    if (_stands) {
      canvas
        ..translate(0, _length)
        ..rotate(-math.pi / 2);
    }
    canvas
      ..clipRRect(_shape)
      ..drawRRect(
        _shape,
        _plain..color = _stands ? look.faderGround : look.ground,
      );
    final fill = Rect.fromLTRB(
      math.min(from, at),
      0,
      math.max(from, at),
      _across,
    );
    canvas
      ..drawRect(fill, _plain..color = look.under)
      ..drawRect(
        fill,
        _plain
          ..color = color.withValues(alpha: look.fill + look.fillLight * glow),
      );
    _drawLight(canvas, at, fill.width, glow, isBelow: at < from);
    if (motion.bars.isNotEmpty) _drawLoop(canvas, at);
    if (markAt case final mark?) {
      final place = mark * _length;
      _drawAcross(
        canvas,
        place,
        look.markWidth,
        place < at ? look.markOnFill : look.mark,
      );
    }
    if (fromMiddle) {
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(from, _across / 2),
          width: look.markWidth,
          height: look.middleMark,
        ),
        _plain..color = look.mark,
      );
    }
    _drawPast(canvas, at, fill.width, glow, isBelow: at < from);
    final width = look.edgeWidth + look.edgeGrowth * motion.press.value;
    _drawAcross(
      canvas,
      clampDouble(at, width / 2, math.max(width / 2, _length - width / 2)),
      width,
      look.edge,
    );
    canvas.restore();
  }

  void _drawAcross(Canvas canvas, double at, double width, Color color) =>
      canvas.drawRect(
        Rect.fromLTWH(at - width / 2, 0, width, _across),
        _plain..color = color,
      );

  /// The light in the fill, from the edge back.
  void _drawLight(
    Canvas canvas,
    double at,
    double width,
    double glow, {
    required bool isBelow,
  }) {
    canvas
      ..save()
      ..translate(at, 0)
      ..scale(isBelow ? 1 : -1, 1)
      ..drawRect(
        Rect.fromLTWH(0, 0, math.min(width, _reach), _across),
        _glow..color = _light(look.glow + (1 - look.glow) * glow),
      )
      ..restore();
  }

  /// The little of it that goes past the edge.
  void _drawPast(
    Canvas canvas,
    double at,
    double width,
    double glow, {
    required bool isBelow,
  }) {
    if (glow == 0 || fromMiddle && width < 2) return;
    canvas
      ..save()
      ..translate(at, 0)
      ..scale((isBelow ? -1 : 1) * (.3 + .7 * glow), 1)
      ..drawRect(
        Rect.fromLTWH(0, 0, _spill, _across),
        _past..color = _light(look.spillLight * glow),
      )
      ..restore();
  }

  /// How much of a shader shows.
  static Color _light(double much) => Color.fromRGBO(0, 0, 0, much);

  /// The bars of one time round: the one at the edge is heard now, those that
  /// were heard are in the fill, and those that come are ahead.
  void _drawLoop(Canvas canvas, double at) {
    final bars = motion.bars;
    final count = bars.length;
    final step = _length / count;
    final now = motion.position * count;
    final first = (now - at / step).floor();
    final middle = _across / 2;
    final light = motion.light;
    for (var i = 0; i < count + 2; i++) {
      final bar = first + i;
      final place = (bar - now) * step;
      var half = 0.0;
      if (motion.repeats || bar >= 0 && bar < count) {
        final loud = bars[bar % count];
        final swing = place <= 0 ? look.barSwing * light * _near(-place) : 0.0;
        half =
            (look.barFloor + (1 - look.barFloor) * loud) *
            middle *
            look.barShare *
            (1 + swing);
      }
      _lines[i * 4] = place;
      _lines[i * 4 + 1] = middle - half;
      _lines[i * 4 + 2] = place;
      _lines[i * 4 + 3] = middle + half;
    }
    canvas
      ..save()
      ..translate(at, 0)
      ..drawRawPoints(ui.PointMode.lines, _lines, _bars)
      ..restore();
  }

  @override
  bool shouldRepaint(covariant _BlockPainter oldDelegate) =>
      super.shouldRepaint(oldDelegate) ||
      axis != oldDelegate.axis ||
      fromMiddle != oldDelegate.fromMiddle ||
      markAt != oldDelegate.markAt;
}
