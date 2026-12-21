import 'dart:math' as math;

import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:meta/meta.dart';

/// A stored value as one parameter types it: the `value`, and whether the
/// stored value lay outside the device's range and was `clamped` into it.
typedef ParameterRead = ({ParameterValue value, bool clamped});

/// How one device parameter is typed.
sealed class ParameterSpec {
  const new(this.name);

  /// The parameter's name in the preset ([AbletonPreset.values]'s key:
  /// `Filter_Frequency`, `Operator.0/Tune/Coarse`).
  final String name;

  /// Types [stored], clamped to the device's range; null when [stored]
  /// cannot be read as this parameter.
  ParameterRead? read(StoredValue stored);
}

/// A continuous parameter in its own unit (Hz, seconds, linear gain, 0..1).
final class NumberSpec extends ParameterSpec {
  /// A continuous parameter over [min]..[max].
  const new(super.name, this.min, this.max);

  /// The device's minimum.
  final double min;

  /// The device's maximum.
  final double max;

  /// Live stores a range's ends as computed floats (19.9999981 for 20 Hz,
  /// 1.99526799 for +6 dB). A value within 1e-5 of [end], relative to
  /// [end] (at least 1e-6, for an end at 0), is snapped to it, not
  /// reported as clamped. The slack follows the end, not the range's width,
  /// so on 0.17..1700 a stored 0.155 is still clamped.
  static double _slack(double end) => math.max(end.abs() * 1e-5, 1e-6);

  @override
  ParameterRead? read(StoredValue stored) {
    final value = double.tryParse(stored.raw);
    if (value == null || !value.isFinite) return null;
    return (
      value: NumberValue(value.clamp(min, max)),
      clamped: value < min - _slack(min) || value > max + _slack(max),
    );
  }
}

/// A stepped parameter: octaves, semitones, a synced-rate step, a count.
final class IntegerSpec extends ParameterSpec {
  /// A stepped parameter over [min]..[max].
  const new(super.name, this.min, this.max);

  /// The device's minimum.
  final int min;

  /// The device's maximum.
  final int max;

  @override
  ParameterRead? read(StoredValue stored) {
    final value = double.tryParse(stored.raw);
    if (value == null || !value.isFinite) return null;
    final step = value.roundToDouble();
    return (
      value: IntegerValue(step.clamp(min, max).toInt()),
      clamped: step < min || step > max,
    );
  }
}

/// An on/off parameter, stored as `true` or `false`.
final class SwitchSpec extends ParameterSpec {
  /// An on/off parameter.
  const new(super.name);

  @override
  ParameterRead? read(StoredValue stored) => switch (stored.raw) {
    'true' => (value: const SwitchValue(true), clamped: false),
    'false' => (value: const SwitchValue(false), clamped: false),
    _ => null,
  };
}

/// A choice among named options, stored as a bare index into [options].
final class ChoiceSpec extends ParameterSpec {
  /// A choice whose stored index `i` means `options[i]`.
  const new(super.name, this.options);

  /// The options' names in stored order.
  final List<String> options;

  @override
  ParameterRead? read(StoredValue stored) {
    final value = double.tryParse(stored.raw);
    if (value == null || !value.isFinite || value != value.roundToDouble()) {
      return null;
    }
    final index = value.toInt();
    if (index < 0 || index >= options.length) return null;
    return (value: ChoiceValue(index, options[index]), clamped: false);
  }
}

/// A choice whose options this package does not name, stored as a bare index
/// below [count].
final class IndexSpec extends ParameterSpec {
  /// A choice among [count] options.
  const new(super.name, this.count);

  /// How many options there are.
  final int count;

  @override
  ParameterRead? read(StoredValue stored) {
    final value = double.tryParse(stored.raw);
    if (value == null || !value.isFinite || value != value.roundToDouble()) {
      return null;
    }
    final index = value.toInt();
    if (index < 0 || index >= count) return null;
    return (value: IntegerValue(index), clamped: false);
  }
}

/// A typed parameter value.
@immutable
sealed class ParameterValue {
  const new();
}

/// A continuous value, clamped to its range.
final class NumberValue extends ParameterValue {
  /// A continuous value.
  const new(this.value);

  /// The value in the parameter's own unit.
  final double value;

  @override
  bool operator ==(Object other) =>
      other is NumberValue && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'NumberValue($value)';
}

/// A stepped value, rounded and clamped to its range, or an unnamed choice's
/// index.
final class IntegerValue extends ParameterValue {
  /// A stepped value.
  const new(this.value);

  /// The step.
  final int value;

  @override
  bool operator ==(Object other) =>
      other is IntegerValue && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'IntegerValue($value)';
}

/// An on/off value.
final class SwitchValue extends ParameterValue {
  /// An on/off value.
  const new(this.on);

  /// Whether the switch is on.
  final bool on;

  @override
  bool operator ==(Object other) => other is SwitchValue && other.on == on;

  @override
  int get hashCode => on.hashCode;

  @override
  String toString() => 'SwitchValue($on)';
}

/// One of a choice's options.
final class ChoiceValue extends ParameterValue {
  /// The option at [index], called [name].
  const new(this.index, this.name);

  /// The stored index.
  final int index;

  /// The option's name. A device's DSP may order its options differently
  /// from the stored order, so engines map by name.
  final String name;

  @override
  bool operator ==(Object other) =>
      other is ChoiceValue && other.index == index && other.name == name;

  @override
  int get hashCode => Object.hash(index, name);

  @override
  String toString() => 'ChoiceValue($index, $name)';
}

/// A preset's values as one device's schema types them.
final class DeviceValues {
  /// Typed values and what could not be typed.
  const new({
    required this.values,
    required this.unmapped,
    required this.missing,
    required this.clamped,
  });

  /// Every parameter the schema typed, by name, in the schema's order.
  final Map<String, ParameterValue> values;

  /// Parameters in the preset that the schema does not know, or whose
  /// stored value it could not read (an enum index out of range, a number
  /// that does not parse).
  final List<String> unmapped;

  /// Parameters of the schema the preset does not store.
  final List<String> missing;

  /// Parameters whose stored value lay outside the device's range, so
  /// [values] holds the nearest end instead.
  final List<String> clamped;
}

/// The parameters of one Live device, typed.
class DeviceSchema {
  /// The schema of [device] (its element name in a preset).
  const new({required this.device, required this.parameters});

  /// The device's element name (`Drift`).
  final String device;

  /// Every parameter the device stores.
  final List<ParameterSpec> parameters;

  /// Types [preset]'s values. [preset] must be a preset of [device].
  DeviceValues read(AbletonPreset preset) {
    if (preset.kind != PresetKind.device || preset.device != device) {
      throw ArgumentError.value(
        preset.device,
        'preset',
        'not a $device device preset',
      );
    }
    final values = <String, ParameterValue>{};
    final unmapped = <String>[];
    final missing = <String>[];
    final clamped = <String>[];
    final known = <String>{};
    for (final spec in parameters) {
      known.add(spec.name);
      final stored = preset.values[spec.name];
      if (stored == null) {
        missing.add(spec.name);
        continue;
      }
      final read = spec.read(stored);
      if (read == null) {
        unmapped.add(spec.name);
        continue;
      }
      values[spec.name] = read.value;
      if (read.clamped) clamped.add(spec.name);
    }
    unmapped.addAll(preset.values.keys.where((name) => !known.contains(name)));
    return DeviceValues(
      values: values,
      unmapped: unmapped,
      missing: missing,
      clamped: clamped,
    );
  }
}
