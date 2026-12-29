import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

/// How the bottom row slides to a tile: a fifth of the way left and one
/// pixel more every sixtieth of a second.
class BoardGlide extends Curve {
  /// Creates a [BoardGlide] over [distance] pixels.
  const new(this.distance);

  /// How far it goes.
  final double distance;

  /// How many sixtieths of a second it takes.
  double get _steps => math.max(1, math.log((distance + 5) / 6) / _rate);

  static final double _rate = math.log(1.25);

  /// How long it takes.
  Duration get duration => Duration(microseconds: (_steps * 1e6 / 60).round());

  @override
  double transformInternal(double t) {
    if (distance <= 0) return 1;
    final left = (distance + 5) * math.exp(-_rate * _steps * t) - 5;
    return (1 - left / distance).clamp(0.0, 1.0);
  }
}

/// How the bottom row runs on after a flick: it loses six hundredths of its
/// speed every sixtieth of a second, and stops at its end.
class BoardFlick extends ClampingScrollPhysics {
  /// Creates a [BoardFlick].
  const new({super.parent});

  /// The most it runs, in pixels a second.
  static const double _most = 3600;

  /// The speed it stops at.
  static const double _least = 30;

  static final double _drag = math.pow(0.94, 60).toDouble();

  @override
  BoardFlick applyTo(ScrollPhysics? ancestor) =>
      BoardFlick(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position.outOfRange) {
      return super.createBallisticSimulation(position, velocity);
    }
    if (velocity.abs() < _least) return null;
    return BoundedFrictionSimulation(
      _drag,
      position.pixels,
      velocity.clamp(-_most, _most),
      position.minScrollExtent,
      position.maxScrollExtent,
    )..tolerance = const Tolerance(velocity: _least);
  }
}
