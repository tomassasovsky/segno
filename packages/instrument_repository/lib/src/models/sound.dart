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
    this.chains = const [],
    this.returns = const [],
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
    return AbletonSound(
      device: device,
      presetName: preset,
      values: _valuesOf(stored, json),
      wavetables: List.unmodifiable(tables.cast<String>()),
      zones: List.unmodifiable([
        for (final zone in zones.cast<Map<String, dynamic>>())
          SampleZone.fromJson(zone),
      ]),
      effects: _effectsOf(json),
      chains: List.unmodifiable([
        for (final chain in _partsOf(json, 'chains'))
          AbletonChain.fromJson(chain),
      ]),
      returns: List.unmodifiable([
        for (final each in _partsOf(json, 'returns'))
          AbletonReturn.fromJson(each),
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

  /// What a rack plays side by side, or a drum rack's pads; empty for a
  /// device.
  final List<AbletonChain> chains;

  /// The returns a rack's chains send to and play into, in their order.
  final List<AbletonReturn> returns;

  /// This sound under the name [presetName].
  AbletonSound named(String presetName) =>
      _with(presetName: presetName, values: values);

  /// This sound with parameter [name] at [value].
  AbletonSound withValue(String name, double value) =>
      withValues({name: value});

  /// This sound with the parameters [changed] names at its values.
  AbletonSound withValues(Map<String, double> changed) => _with(
    presetName: presetName,
    values: Map.unmodifiable({...values, ...changed}),
  );

  AbletonSound _with({
    required String presetName,
    required Map<String, double> values,
  }) => AbletonSound(
    device: device,
    presetName: presetName,
    values: values,
    wavetables: wavetables,
    zones: zones,
    effects: effects,
    chains: chains,
    returns: returns,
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
    if (chains.isNotEmpty)
      'chains': [for (final chain in chains) chain.toJson()],
    if (returns.isNotEmpty)
      'returns': [for (final each in returns) each.toJson()],
  };

  @override
  List<Object?> get props => [
    device,
    presetName,
    values,
    wavetables,
    zones,
    effects,
    chains,
    returns,
  ];
}

/// The objects [json] lists as [name], none when it lists nothing.
List<Map<String, dynamic>> _partsOf(Map<String, dynamic> json, String name) {
  final parts = json[name] ?? const <Object?>[];
  if (parts is! List || parts.any((part) => part is! Map<String, dynamic>)) {
    throw FormatException('Malformed Ableton sound $name', json);
  }
  return parts.cast<Map<String, dynamic>>();
}

List<AbletonEffect> _effectsOf(
  Map<String, dynamic> json, [
  String name = 'effects',
]) => List.unmodifiable([
  for (final effect in _partsOf(json, name)) AbletonEffect.fromJson(effect),
]);

/// The keys or velocities a rack's chain plays, [low] to [high]: at their own
/// velocity from [fadeLow] to [fadeHigh], and softer towards the ends.
final class ChainRange extends Equatable {
  /// A range, whole unless it says otherwise.
  const new({
    this.low = 0,
    this.high = 127,
    this.fadeLow = 0,
    this.fadeHigh = 127,
  });

  factory _fromJson(Object? json) {
    if (json == null) return const ChainRange();
    final [low, high, fadeLow, fadeHigh] = _wholeNumbers(json, 4);
    return ChainRange(
      low: low,
      high: high,
      fadeLow: fadeLow,
      fadeHigh: fadeHigh,
    );
  }

  /// The lowest it plays, 0..127.
  final int low;

  /// The highest it plays, 0..127.
  final int high;

  /// The lowest it plays at full velocity.
  final int fadeLow;

  /// The highest it plays at full velocity.
  final int fadeHigh;

  @override
  List<Object?> get props => [low, high, fadeLow, fadeHigh];
}

/// Where the expression of a chain's instrument rests while it is not played,
/// 0..1: null where that of the rack it is in does, at 0 for the slot's own.
final class ChainRests extends Equatable {
  /// Rests; none unless it says otherwise.
  const new({this.modulation, this.pressure, this.slide});

  factory _fromJson(Object? json) {
    if (json == null) return const ChainRests();
    if (json is! Map<String, dynamic> ||
        json.values.any((rest) => rest is! num || rest < 0 || rest > 1)) {
      throw FormatException('Malformed chain rests', json);
    }
    double? rest(String name) => (json[name] as num?)?.toDouble();
    return ChainRests(
      modulation: rest('modulation'),
      pressure: rest('pressure'),
      slide: rest('slide'),
    );
  }

  /// The modulation wheel.
  final double? modulation;

  /// The pressure.
  final double? pressure;

  /// The slide.
  final double? slide;

  /// The JSON form.
  Map<String, dynamic> toJson() => {
    'modulation': ?modulation,
    'pressure': ?pressure,
    'slide': ?slide,
  };

  @override
  List<Object?> get props => [modulation, pressure, slide];
}

/// What makes a chain a drum rack's pad: the one key it answers.
final class ChainPad extends Equatable {
  /// A pad on the key [note], playing [plays].
  const new({required this.note, required this.plays, this.choke = 0});

  /// The key it answers, 0..127.
  final int note;

  /// The note it plays its instrument at, 0..127.
  final int plays;

  /// Its choke group: a pad of it silences the others. 0 for none.
  final int choke;

  @override
  List<Object?> get props => [note, plays, choke];
}

/// One of the sounds a rack plays side by side.
final class AbletonChain extends Equatable {
  /// A chain playing [sound].
  const new({
    required this.sound,
    this.noteEffects = const [],
    this.rests = const ChainRests(),
    this.pad,
    this.keys = const ChainRange(),
    this.velocities = const ChainRange(),
    this.output,
    this.sends = const [],
  });

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) {
    final sound = json['sound'];
    if (sound is! Map<String, dynamic>) {
      throw FormatException('Malformed rack chain', json);
    }
    final pad = json['pad'];
    final padNumbers = pad == null ? null : _wholeNumbers(pad as Object, 3);
    return AbletonChain(
      sound: AbletonSound.fromJson(sound),
      noteEffects: _effectsOf(json, 'noteEffects'),
      rests: ChainRests._fromJson(json['rests']),
      pad: padNumbers == null
          ? null
          : ChainPad(
              note: padNumbers[0],
              plays: padNumbers[1],
              choke: padNumbers[2],
            ),
      keys: ChainRange._fromJson(json['keys']),
      velocities: ChainRange._fromJson(json['velocities']),
      output: _outputOf(json),
      sends: _sendsOf(json),
    );
  }

  /// What it plays, with its effects, its volume and pan last.
  final AbletonSound sound;

  /// What its notes pass before they reach [sound], in series.
  final List<AbletonEffect> noteEffects;

  /// Where [sound]'s expression rests.
  final ChainRests rests;

  /// The key it answers in a drum rack; null for a chain that plays [keys]
  /// and [velocities].
  final ChainPad? pad;

  /// The keys it plays.
  final ChainRange keys;

  /// The velocities it plays.
  final ChainRange velocities;

  /// The return it plays into; null for the rack's own sound.
  final int? output;

  /// The gain it sends each of its rack's returns, in their order; those it
  /// leaves out get nothing.
  final List<double> sends;

  /// The JSON form.
  Map<String, dynamic> toJson() => {
    'sound': sound.toJson(),
    if (noteEffects.isNotEmpty)
      'noteEffects': [for (final effect in noteEffects) effect.toJson()],
    if (rests != const ChainRests()) 'rests': rests.toJson(),
    if (pad case final pad?) 'pad': pad.props,
    if (keys != const ChainRange()) 'keys': keys.props,
    if (velocities != const ChainRange()) 'velocities': velocities.props,
    ..._routeJson(output, sends),
  };

  @override
  List<Object?> get props => [
    sound,
    noteEffects,
    rests,
    pad,
    keys,
    velocities,
    output,
    sends,
  ];
}

/// A return of a rack: effects that play what its chains send it.
final class AbletonReturn extends Equatable {
  /// A return playing through [effects].
  const new({this.effects = const [], this.output, this.sends = const []});

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) => AbletonReturn(
    effects: _effectsOf(json),
    output: _outputOf(json),
    sends: _sendsOf(json),
  );

  /// Its effects in series, its volume and pan last.
  final List<AbletonEffect> effects;

  /// The return it plays into; null for the rack's own sound.
  final int? output;

  /// The gain it sends each return, as a chain's.
  final List<double> sends;

  /// The JSON form.
  Map<String, dynamic> toJson() => {
    if (effects.isNotEmpty)
      'effects': [for (final effect in effects) effect.toJson()],
    ..._routeJson(output, sends),
  };

  @override
  List<Object?> get props => [effects, output, sends];
}

Map<String, dynamic> _routeJson(int? output, List<double> sends) => {
  'output': ?output,
  if (sends.isNotEmpty) 'sends': sends,
};

int? _outputOf(Map<String, dynamic> json) {
  final output = json['output'];
  if (output is! int?) throw FormatException('Malformed rack output', json);
  return output;
}

List<double> _sendsOf(Map<String, dynamic> json) {
  final sends = json['sends'] ?? const <Object?>[];
  if (sends is! List || sends.any((gain) => gain is! num || !gain.isFinite)) {
    throw FormatException('Malformed rack sends', json);
  }
  return List.unmodifiable([for (final gain in sends.cast<num>()) gain + 0.0]);
}

/// The [count] whole numbers [json] lists.
List<int> _wholeNumbers(Object json, int count) {
  if (json is! List || json.length != count || json.any((n) => n is! int)) {
    throw FormatException('Malformed rack chain', json);
  }
  return json.cast<int>();
}

/// An effect a rack plays: one of sound after its instrument, or one of notes
/// before it.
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
