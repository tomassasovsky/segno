import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:companion_ui/src/widgets/slider_paint.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The block of a slider bent into a ring: flat, open at the bottom, with a
/// white edge at the value. It is as large as the square it is given.
class SliderDial extends StatelessWidget {
  /// Creates a [SliderDial].
  const new({
    required this.motion,
    required this.color,
    required this.thickness,
    super.key,
  });

  /// How it stands.
  final SliderMotion motion;

  /// The colour of the fill.
  final Color color;

  /// How thick the ring is.
  final double thickness;

  @override
  Widget build(BuildContext context) => SliderPaint(
    painter: _DialPainter(
      motion: motion,
      look: context.sliderLook,
      color: color,
      thickness: thickness,
    ),
  );
}

class _DialPainter extends SliderPainter {
  new({
    required super.motion,
    required super.look,
    required super.color,
    required this.thickness,
  });

  /// The value runs from half past seven to half past four.
  static const double _sweep = math.pi * 1.5;
  static const double _start = math.pi * .75;

  final double thickness;
  Offset _middle = Offset.zero;
  Rect _ring = Rect.zero;
  double _radius = 1;

  /// How far the light goes behind the edge, and past it.
  double _reach = 0;
  double _spill = 0;

  late final Paint _plain = _stroke();
  late final Paint _glow = _stroke();
  late final Paint _past = _stroke();
  final Paint _edge = Paint();

  Paint _stroke() => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = thickness;

  @override
  void prepare(Size size) {
    _middle = size.center(Offset.zero);
    _radius = math.max(1, (size.shortestSide - thickness) / 2);
    _ring = Rect.fromCircle(center: Offset.zero, radius: _radius);
    _reach = _sweep * look.glowReach;
    _spill = look.spill / _radius;
    _glow.shader = _fade(_reach);
    _past.shader = _fade(_spill);
  }

  ui.Shader _fade(double to) => ui.Gradient.sweep(
    Offset.zero,
    [color, color.withValues(alpha: 0)],
    null,
    TileMode.clamp,
    0,
    to,
  );

  @override
  void draw(Canvas canvas) {
    final fill = clampDouble(motion.value, 0, 1) * _sweep;
    final glow = motion.glow;
    canvas
      ..save()
      ..translate(_middle.dx, _middle.dy)
      ..rotate(_start)
      ..drawArc(_ring, 0, _sweep, false, _plain..color = look.ground)
      ..drawArc(_ring, 0, fill, false, _plain..color = look.under)
      ..drawArc(
        _ring,
        0,
        fill,
        false,
        _plain
          ..color = color.withValues(alpha: look.fill + look.fillLight * glow),
      )
      ..rotate(fill)
      ..drawArc(
        _ring,
        0,
        math.min(_spill, _sweep - fill),
        false,
        _past..color = Color.fromRGBO(0, 0, 0, look.spillLight * glow),
      )
      ..scale(1, -1)
      ..drawArc(
        _ring,
        0,
        math.min(fill, _reach),
        false,
        _glow
          ..color = Color.fromRGBO(0, 0, 0, look.glow + (1 - look.glow) * glow),
      );
    // Inside the ring at both ends, as in a block.
    final width = look.edgeWidth + look.edgeGrowth * motion.press.value;
    final half = width / 2 / _radius;
    canvas
      ..rotate(fill - clampDouble(fill, half, _sweep - half))
      ..drawRect(
        Rect.fromCenter(
          center: Offset(_radius, 0),
          width: thickness,
          height: width,
        ),
        _edge..color = look.edge,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(covariant _DialPainter oldDelegate) =>
      super.shouldRepaint(oldDelegate) || thickness != oldDelegate.thickness;
}
