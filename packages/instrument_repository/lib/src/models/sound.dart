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
    this.zones = const [],
    this.effects = const [],
  });

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) {
    final device = json['device'];
    final preset = json['preset'];
    final stored = json['values'];
    if (device is! String || preset is! String || stored is! Map) {
      throw FormatException('Malformed Ableton sound', json);
    }
    final tables = json['wavetables'] ?? const <Object?>[];
    if (tables is! List || tables.any((name) => name is! String)) {
      throw FormatException('Malformed Ableton sound wavetables', json);
    }
    final zones = json['zones'] ?? const <Object?>[];
    if (zones is! List || zones.any((zone) => zone is! Map<String, dynamic>)) {
      throw FormatException('Malformed Ableton sound zones', json);
    }
    final effects = json['effects'] ?? const <Object?>[];
    if (effects is! List || effects.any((e) => e is! Map<String, dynamic>)) {
      throw FormatException('Malformed Ableton sound effects', json);
    }
    return AbletonSound(
      device: device,
      presetName: preset,
      values: _valuesOf(stored, json),
      wavetables: List.unmodifiable(tables.cast<String>()),
      zones: List.unmodifiable([
        for (final zone in zones.cast<Map<String, dynamic>>())
          SampleZone.fromJson(zone),
      ]),
      effects: List.unmodifiable([
        for (final effect in effects.cast<Map<String, dynamic>>())
          AbletonEffect.fromJson(effect),
      ]),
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

  /// The sample zones a sample player (Simpler, Sampler) plays, in the
  /// preset's order; empty for another device.
  final List<SampleZone> zones;

  /// The effects a rack plays after its instrument, in series: Live's, and
  /// its chains' mixers. Empty for a device's own preset.
  final List<AbletonEffect> effects;

  /// This sound with parameter [name] at [value].
  AbletonSound withValue(String name, double value) =>
      withValues({name: value});

  /// This sound with the parameters [changed] names at its values.
  AbletonSound withValues(Map<String, double> changed) => AbletonSound(
    device: device,
    presetName: presetName,
    values: Map.unmodifiable({...values, ...changed}),
    wavetables: wavetables,
    zones: zones,
    effects: effects,
  );

  /// The JSON form.
  Map<String, dynamic> toJson() => {
    'device': device,
    'preset': presetName,
    'values': values,
    if (wavetables.isNotEmpty) 'wavetables': wavetables,
    if (zones.isNotEmpty) 'zones': [for (final zone in zones) zone.toJson()],
    if (effects.isNotEmpty)
      'effects': [for (final effect in effects) effect.toJson()],
  };

  @override
  List<Object?> get props => [
    device,
    presetName,
    values,
    wavetables,
    zones,
    effects,
  ];
}

/// An effect a rack plays after its instrument.
final class AbletonEffect extends Equatable {
  /// The effect [device] with [values], playing [samples].
  const new({
    required this.device,
    required this.values,
    this.samples = const [],
  });

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) {
    final device = json['device'];
    final stored = json['values'];
    if (device is! String || stored is! Map) {
      throw FormatException('Malformed effect', json);
    }
    final samples = json['samples'] ?? const <Object?>[];
    if (samples is! List || samples.any((place) => place is! String)) {
      throw FormatException('Malformed effect samples', json);
    }
    return AbletonEffect(
      device: device,
      values: _valuesOf(stored, json),
      samples: List.unmodifiable(samples.cast<String>()),
    );
  }

  /// Its element name in a preset (`Saturator`); a chain's mixer has one
  /// too.
  final String device;

  /// Each parameter's value by its name in the preset, in the units the
  /// preset stores them in.
  final Map<String, double> values;

  /// The files of the impulse response it plays, by their places among
  /// Live's samples: one, or one for each side of the input.
  final List<String> samples;

  /// The JSON form.
  Map<String, dynamic> toJson() => {
    'device': device,
    'values': values,
    if (samples.isNotEmpty) 'samples': samples,
  };

  @override
  List<Object?> get props => [device, values, samples];
}

/// The parameter values [stored] in [json], a sound or a part of one.
Map<String, double> _valuesOf(
  Map<dynamic, dynamic> stored,
  Map<String, dynamic> json,
) {
  final values = <String, double>{};
  for (final MapEntry(:key, :value) in stored.entries) {
    if (key is! String || value is! num || !value.isFinite) {
      throw FormatException('Malformed Ableton sound value', json);
    }
    values[key] = value.toDouble();
  }
  return Map.unmodifiable(values);
}

/// One sample zone of a sample player's sound: the sample it plays, by its
/// place in Live's Core Library, and its settings.
final class SampleZone extends Equatable {
  /// A zone playing the sample at [place] with [values].
  const new({required this.place, required this.values});

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) {
    final place = json['place'];
    final stored = json['values'];
    if (place is! String || stored is! Map) {
      throw FormatException('Malformed sample zone', json);
    }
    return SampleZone(place: place, values: _valuesOf(stored, json));
  }

  /// The sample's place in Live's Core Library
  /// (`Samples/One Shots/Drums/Kick 1.aif`).
  final String place;

  /// Each setting by its name in the zone (`KeyRange/Min`, `RootKey`), in
  /// the units the preset stores them in.
  final Map<String, double> values;

  /// The JSON form.
  Map<String, dynamic> toJson() => {'place': place, 'values': values};

  @override
  List<Object?> get props => [place, values];
}
