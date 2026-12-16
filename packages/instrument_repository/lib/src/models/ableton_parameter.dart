import 'dart:math' as math;

import 'package:equatable/equatable.dart';

/// How a device parameter's value reads.
enum AbletonParameterKind {
  /// A continuous value over [AbletonParameter.min]..[AbletonParameter.max].
  number,

  /// A whole number over [AbletonParameter.min]..[AbletonParameter.max].
  integer,

  /// Off (`0`) or on (`1`).
  toggle,

  /// The index of one of [AbletonParameter.options].
  choice,
}

/// One parameter of a Live device, as an editor shows it: its name in the
/// preset, its kind and its range in the units the preset stores.
class AbletonParameter extends Equatable {
  /// Creates an [AbletonParameter].
  const new({
    required this.name,
    required this.kind,
    required this.min,
    required this.max,
    required this.defaultValue,
    this.options = const [],
  });

  /// The parameter's element name in the preset (`Filter_Frequency`).
  final String name;

  /// How its value reads.
  final AbletonParameterKind kind;

  /// The lowest value.
  final double min;

  /// The highest value.
  final double max;

  /// The value the device starts it at, before any preset.
  final double defaultValue;

  /// A choice's option names, by stored index; empty for other kinds.
  final List<String> options;

  /// [value] as this parameter takes it, as the engine keeps it: within
  /// [min]..[max], and rounded half up to a whole number for an integer, a
  /// toggle or a choice.
  double settle(double value) {
    final inRange = math.min(math.max(value, min), max);
    return kind == AbletonParameterKind.number
        ? inRange
        : (inRange + 0.5).floorToDouble();
  }

  @override
  List<Object?> get props => [name, kind, min, max, defaultValue, options];
}
