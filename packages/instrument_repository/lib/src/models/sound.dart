import 'package:equatable/equatable.dart';

/// What an instrument plays: one of Segno's patches, or a Live device's
/// sound read from a preset (SEG-109).
sealed class Sound extends Equatable {
  const new();
}

/// One of the engine's patches, with its family's three parameters.
final class PatchSound extends Sound {
  /// Plays patch [id] with [params] (three, 0..100 each).
  const new({required this.id, required this.params});

  /// The patch id (`piano`, `synth-bass`, …). A build that lacks it shows
  /// the sound as unavailable and keeps the definition.
  final String id;

  /// The family's three parameters, 0..100 each.
  final List<double> params;

  @override
  List<Object?> get props => [id, params];
}

/// A Live device's sound: the values Segno plays, kept apart from the preset
/// file they were read from, so the sound plays with the drive removed.
final class AbletonSound extends Sound {
  /// Plays [device] with [values], read from the preset [presetName].
  const new({
    required this.device,
    required this.presetName,
    required this.values,
    this.wavetables = const [],
  });

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) {
    final device = json['device'];
    final preset = json['preset'];
    final stored = json['values'];
    if (device is! String || preset is! String || stored is! Map) {
      throw FormatException('Malformed Ableton sound', json);
    }
    final values = <String, double>{};
    for (final MapEntry(:key, :value) in stored.entries) {
      if (key is! String || value is! num || !value.isFinite) {
        throw FormatException('Malformed Ableton sound value', json);
      }
      values[key] = value.toDouble();
    }
    final tables = json['wavetables'] ?? const <Object?>[];
    if (tables is! List || tables.any((name) => name is! String)) {
      throw FormatException('Malformed Ableton sound wavetables', json);
    }
    return AbletonSound(
      device: device,
      presetName: preset,
      values: Map.unmodifiable(values),
      wavetables: List.unmodifiable(tables.cast<String>()),
    );
  }

  /// The device's element name in its presets (`Drift`). A device this
  /// build does not play leaves the instrument unavailable, its definition
  /// kept.
  final String device;

  /// The preset's name as Live's browser shows it.
  final String presetName;

  /// Each parameter's value by its name in the preset, in the units the
  /// preset stores them in (Hz, seconds, linear gain, semitones, `0`/`1` for
  /// a switch, an option's stored index for a choice). The amounts of Meld's
  /// matrix and Operator's drawn harmonics are held only when they are not
  /// zero.
  final Map<String, double> values;

  /// The wavetables Wavetable's two oscillators play, by the names Live
  /// gives its own (`Basic Shapes`), in the order of the oscillators; empty
  /// for another device. An empty name plays the built-in table.
  final List<String> wavetables;

  /// This sound with parameter [name] at [value].
  AbletonSound withValue(String name, double value) =>
      withValues({name: value});

  /// This sound with the parameters [changed] names at its values.
  AbletonSound withValues(Map<String, double> changed) => AbletonSound(
    device: device,
    presetName: presetName,
    values: Map.unmodifiable({...values, ...changed}),
    wavetables: wavetables,
  );

  /// The JSON form.
  Map<String, dynamic> toJson() => {
    'device': device,
    'preset': presetName,
    'values': values,
    if (wavetables.isNotEmpty) 'wavetables': wavetables,
  };

  @override
  List<Object?> get props => [device, presetName, values, wavetables];
}
