import 'dart:math' as math;

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/models/ableton_parameter.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:segno_engine/segno_engine.dart' show InstrumentDevice;

/// One parameter the engine takes: its name in the preset, the range the
/// engine clamps it to, and whether it steps in whole numbers.
typedef AbletonRange = ({String name, double min, double max, bool whole});

/// [value] as the engine keeps it in [range]: clamped, and rounded half up
/// when it steps in whole numbers.
double settleIn(AbletonRange range, double value) {
  final inRange = math.min(math.max(value, range.min), range.max);
  return range.whole ? (inRange + 0.5).floorToDouble() : inRange;
}

/// A Live device this build plays from its presets: the engine device, the
/// schema that types its presets, and its parameters by preset name in the
/// engine's order, with the engine's ranges.
final class AbletonDeviceTable {
  /// A device table.
  new({
    required this.engine,
    required this.schema,
    required this.parameters,
    this.fixed = const {},
    this.sparse = const {},
    this.unplayed = const {},
    this.refuses,
    this.tableNames = const [],
    this.absent = const {},
    this.zoneParameters = const [],
    this.playedAs = const {},
    this.optionsPlayedAs = const {},
    this.zonePlayedAs = const {},
  });

  /// The table of a device whose [schema] lists exactly what the engine
  /// takes, in its order and over its ranges. A parameter whose name
  /// [sparse] matches is one of [AbletonDeviceTable.sparse].
  factory ofSchema({
    required InstrumentDevice engine,
    required DeviceSchema schema,
    Pattern? sparse,
    Set<String> fixed = const {},
    Map<String, String> unplayed = const {},
    bool Function(AbletonPreset preset)? refuses,
    List<String> tableNames = const [],
    Map<String, double> absent = const {},
    List<ParameterSpec> zoneParameters = const [],
    Map<String, double> playedAs = const {},
    Map<String, List<int>> optionsPlayedAs = const {},
    Map<String, double> zonePlayedAs = const {},
  }) => AbletonDeviceTable(
    playedAs: playedAs,
    optionsPlayedAs: optionsPlayedAs,
    zonePlayedAs: zonePlayedAs,
    engine: engine,
    schema: schema,
    tableNames: tableNames,
    absent: absent,
    fixed: fixed,
    zoneParameters: List.unmodifiable(zoneParameters.map(_rangeOf)),
    parameters: List.unmodifiable(schema.parameters.map(_rangeOf)),
    sparse: {
      if (sparse != null)
        for (final spec in schema.parameters)
          if (spec.name.contains(sparse)) spec.name,
    },
    unplayed: unplayed,
    refuses: refuses,
  );

  /// The engine device a slot plays.
  final InstrumentDevice engine;

  /// Types and checks the device's presets.
  final DeviceSchema schema;

  /// Every parameter the engine takes, by its name in the preset, in the
  /// engine's order, each with the range the engine clamps it to.
  final List<AbletonRange> parameters;

  /// Parameters kept as the preset stores them and never offered for
  /// editing (Drift's serial number, which seeds its randomness; which of
  /// the sample players' two regions a preset plays).
  final Set<String> fixed;

  /// Amounts that are mostly zero (Meld's matrix, Operator's drawn
  /// harmonics): a sound keeps only those that are not, and one it does not
  /// hold plays as zero.
  final Set<String> sparse;

  /// The settings naming the wavetables the device's oscillators play
  /// (Wavetable's `SpriteName1` and `SpriteName2`), in their order: text a
  /// sound keeps in [AbletonSound.wavetables].
  final List<String> tableNames;

  /// The value a parameter takes when the preset does not store it: the
  /// parts of a sample player a preset never opened ([samplerSlots]).
  final Map<String, double> absent;

  /// Every setting of a sample zone the engine takes, by its name in the
  /// zone, in the engine's order, with the engine's ranges; empty for a
  /// device that plays no samples.
  final List<AbletonRange> zoneParameters;

  /// Parameters the device plays at one value whatever the sound stores:
  /// the parts of the shared sample player the other device does not use
  /// (Sampler's sample loop, which Simpler drives).
  final Map<String, double> playedAs;

  /// Options the device numbers its own way: for each such parameter, the
  /// engine's option for each stored one, by its index.
  final Map<String, List<int>> optionsPlayedAs;

  /// Zone settings the device plays at one value whatever the zone stores
  /// (Simpler's zone loops, which its own loop settings replace).
  final Map<String, double> zonePlayedAs;

  /// What a preset may ask for that this build does not play, by the stored
  /// text that asks for it: such a preset does not play, rather than sound
  /// wrong.
  final Map<String, String> unplayed;

  /// What else a preset may ask for that this build does not play, when no
  /// one stored text tells it: true for such a preset.
  final bool Function(AbletonPreset preset)? refuses;

  /// Whether [preset] asks for a part of the device this build does not
  /// play ([unplayed], [refuses]).
  bool needsUnplayed(AbletonPreset preset) =>
      unplayed.entries.any(
        (part) => preset.values[part.key]?.raw == part.value,
      ) ||
      (refuses?.call(preset) ?? false);

  /// [sound]'s values in the engine's order, each kept in its range, or
  /// null when they are not exactly this device's parameters (one missing
  /// that is not [sparse], or one it does not have): the build cannot play
  /// them as stored.
  List<double>? engineValues(AbletonSound sound) {
    final values = <double>[];
    var held = 0;
    for (final range in parameters) {
      final value = sound.values[range.name];
      if (value == null) {
        if (!sparse.contains(range.name)) return null;
        values.add(0);
        continue;
      }
      if (!value.isFinite) return null;
      held++;
      final played = playedAs[range.name] ?? value;
      final options = optionsPlayedAs[range.name];
      values.add(
        settleIn(
          range,
          options == null
              ? played
              : options[played.round().clamp(0, options.length - 1)]
                    .toDouble(),
        ),
      );
    }
    return held == sound.values.length ? values : null;
  }

  /// [zone]'s settings in the engine's order, each kept in its range, or
  /// null when they are not exactly [zoneParameters].
  List<double>? zoneValues(SampleZone zone) {
    if (zone.values.length != zoneParameters.length) return null;
    final values = <double>[];
    for (final range in zoneParameters) {
      final value = zone.values[range.name];
      if (value == null || !value.isFinite) return null;
      values.add(settleIn(range, zonePlayedAs[range.name] ?? value));
    }
    return values;
  }

  /// The parameters for an editor, in the engine's order, with the
  /// engine's ranges and its [defaults] (one for each of [parameters]);
  /// [fixed] ones left out.
  List<AbletonParameter> editable(List<double> defaults) {
    final specs = {for (final spec in schema.parameters) spec.name: spec};
    return List.unmodifiable([
      for (final (i, range) in parameters.indexed)
        if (!fixed.contains(range.name))
          _parameterOf(specs[range.name]!, range, defaults[i]),
    ]);
  }

  /// [preset]'s sound, or null when the preset does not store every
  /// parameter the engine takes ([sparse] ones aside) in a form the schema
  /// reads, as a finite number, or asks for a part this build does not play
  /// ([needsUnplayed]). The values are the stored ones, as written:
  /// [engineValues] keeps each in the engine's range when it is sent.
  AbletonSound? soundOf(AbletonPreset preset) {
    if (preset.kind != PresetKind.device ||
        preset.device != schema.device ||
        needsUnplayed(preset)) {
      return null;
    }
    final typed = schema.read(preset).values;
    final values = <String, double>{};
    for (final range in parameters) {
      final raw = preset.values[range.name]?.raw;
      final sparse = this.sparse.contains(range.name);
      if (raw == null && sparse) continue;
      final fallback = absent[range.name];
      if (raw == null && fallback != null) {
        values[range.name] = fallback;
        continue;
      }
      final value = switch (raw) {
        'true' => 1.0,
        'false' => 0.0,
        null => null,
        _ => double.tryParse(raw),
      };
      if (!typed.containsKey(range.name) || value == null || !value.isFinite) {
        return null;
      }
      if (value == 0 && sparse) continue;
      values[range.name] = value;
    }
    final zones = <SampleZone>[];
    if (zoneParameters.isNotEmpty) {
      for (final part in preset.sampleParts) {
        final zone = _zoneOf(part);
        if (zone == null) return null;
        zones.add(zone);
      }
    }
    return AbletonSound(
      device: schema.device,
      presetName: preset.name,
      values: Map.unmodifiable(values),
      wavetables: List.unmodifiable([
        for (final name in tableNames) preset.values[name]?.raw ?? '',
      ]),
      zones: List.unmodifiable(zones),
    );
  }

  /// The zone [part] stores, or null when it does not store a sample's
  /// place and every setting the engine takes as a finite number, or asks
  /// for warped playback, which this build does not play.
  SampleZone? _zoneOf(Map<String, StoredValue> part) {
    final place = part[samplerZonePlace]?.raw;
    if (place == null || part['SampleWarpProperties/IsWarped']?.raw == 'true') {
      return null;
    }
    final values = <String, double>{};
    for (final range in zoneParameters) {
      final value = switch (part[range.name]?.raw) {
        'true' => 1.0,
        'false' => 0.0,
        final raw => double.tryParse(raw ?? ''),
      };
      if (value == null || !value.isFinite) return null;
      values[range.name] = value;
    }
    return SampleZone(place: place, values: Map.unmodifiable(values));
  }
}

/// The devices this build plays from presets, by their element name.
final Map<String, AbletonDeviceTable> abletonDevices = Map.unmodifiable({
  'Drift': AbletonDeviceTable(
    engine: InstrumentDevice.drift,
    schema: DriftSchema(),
    parameters: _driftParameters,
    fixed: const {'Global_SerialNumber'},
  ),
  'Operator': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.operator,
    schema: OperatorSchema(),
    sparse: '/Harmonics.',
    // Live's older filters.
    unplayed: const {'Globals/LegacyMode': 'true'},
  ),
  'InstrumentMeld': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.meld,
    schema: MeldSchema(),
    sparse: '$meldConnections/',
  ),
  'UltraAnalog': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.analog,
    schema: AnalogSchema(),
  ),
  'LoungeLizard': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.electric,
    schema: ElectricSchema(),
  ),
  'StringStudio': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.tension,
    schema: TensionSchema(),
  ),
  'Collision': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.collision,
    schema: CollisionSchema(),
  ),
  'InstrumentVector': AbletonDeviceTable.ofSchema(
    engine: InstrumentDevice.wavetable,
    schema: WavetableSchema(),
    sparse: '$wavetableConnections/',
    tableNames: wavetableNames,
  ),
  for (final device in samplerDevices)
    device: AbletonDeviceTable.ofSchema(
      engine: InstrumentDevice.sampler,
      schema: SamplerSchema(device),
      absent: _samplerAbsent,
      fixed: const {'Player/LoopModulators/IsModulated'},
      zoneParameters: samplerZoneParameters,
      // Simpler plays its own loop over the whole sample; Sampler plays
      // each zone's loops, the whole sample from its start.
      zonePlayedAs: device == 'OriginalSimpler'
          ? const {'SustainLoop/Mode': 0, 'ReleaseLoop/Mode': 3}
          : const {},
      playedAs: device == 'OriginalSimpler'
          ? const {}
          : const {
              'Player/LoopModulators/SampleStart': 0,
              'Player/LoopModulators/SampleLength': 1,
              'Player/LoopModulators/LoopOn': 0,
              'Player/LoopModulators/LoopLength': 1,
              'Player/LoopModulators/LoopFade': 0,
            },
      // Sampler numbers the older filter types its own way: its options 2,
      // 3 and 4 are Simpler's 1, 3 and 5, which play 6 dB quieter; its
      // others are types Simpler does not have, played at full level.
      optionsPlayedAs: device == 'OriginalSimpler'
          ? const {}
          : const {
              '$samplerFilter/LegacyType': [0, 0, 1, 3, 5, 0, 0],
            },
      // Slicing, and Live's older filters.
      unplayed: const {
        'Globals/PlaybackMode': '2',
        'Globals/LegacyMode': 'true',
      },
      refuses: _samplerUnplayed,
    ),
});

/// What a sample player's connections may drive that this build does not
/// play yet, by the index the connection stores ([samplerModTargets]):
/// the sample selector, and Time from a source that moves during a note
/// (Time is taken as the note starts). The older filters' Q is not here:
/// only those filters read it, and a preset that plays them does not play.
final int _samplerSelector = samplerModTargets.indexOf('sampleSelector');
final int _samplerTime = samplerModTargets.indexOf('time');

/// Every connection's target setting in a sample player's preset.
final List<String> _samplerConnections = [
  for (final spec in SamplerSchema(samplerDevices.last).parameters)
    if (spec.name.endsWith('/Connection')) spec.name,
];

/// The switch that turns each source of a sample player's connections on,
/// by where its connections sit; the key, the velocities and the
/// controllers are always on.
final Map<String, String> _samplerSourceSwitches = {
  for (final (index, lfo) in samplerAuxLfos.indexed)
    '$lfo/ModDst': 'AuxLfos.$index/IsOn',
  '$samplerAuxEnvelope/ModDst': 'AuxEnv/IsOn',
};

/// Whether [preset] uses a part of the sample player this build does not
/// play: a connection with an amount, from a source that is on, to the
/// sample selector, or to Time from an LFO or the auxiliary envelope; or a
/// zone's loop detuned.
bool _samplerUnplayed(AbletonPreset preset) {
  for (final part in preset.sampleParts) {
    for (final loop in const ['SustainLoop', 'ReleaseLoop']) {
      final detune = double.tryParse(part['$loop/Detune']?.raw ?? '');
      if (detune != null && detune != 0) return true;
    }
  }
  String? raw(String name) => preset.values[name]?.raw;
  double? number(String name) => double.tryParse(raw(name) ?? '');
  for (final name in _samplerConnections) {
    final target = number(name)?.round();
    if (target != _samplerSelector && target != _samplerTime) continue;
    if (number('${name.substring(0, name.length - 10)}Amount') == 0) continue;
    final source = _samplerSourceSwitches.entries
        .where((entry) => name.startsWith('${entry.key}/'))
        .map((entry) => entry.value)
        .firstOrNull;
    if (source != null && raw(source) != 'true') continue;
    if (target == _samplerTime && source == null) continue;
    return true;
  }
  return false;
}

/// What a sample player's parts a preset never opened play as: off, with
/// the settings the device starts them at.
final Map<String, double> _samplerAbsent = Map.unmodifiable({
  for (final spec in SamplerSchema(samplerDevices.first).parameters)
    for (final slot in samplerSlots)
      if (spec.name.startsWith('$slot/'))
        spec.name: _slotDefaults[spec.name.substring(slot.length + 1)] ?? 0,
});

/// The settings a part of a sample player starts at, by their name inside
/// it; any other starts at 0.
const Map<String, double> _slotDefaults = {
  'Freq': 22000,
  'Envelope/AttackTime': 0.1,
  'Envelope/DecayTime': 600,
  'Envelope/DecayLevel': 1,
  'Envelope/DecaySlope': 1,
  'Envelope/SustainLevel': 0.5,
  'Envelope/ReleaseTime': 50,
  'Envelope/ReleaseSlope': 1,
  'Envelope/LoopTime': 100,
  'AttackTime': 0.1,
  'DecayTime': 600,
  'DecayLevel': 1,
  'DecaySlope': 1,
  'SustainLevel': 0.5,
  'ReleaseTime': 50,
  'ReleaseSlope': 1,
  'LoopTime': 100,
  'Frequency': 1,
  'Smooth': 0.5,
  'Attack': 0.1,
  'Volume': 1,
  'TuneCoarse': 1,
  'FreqFixed': 100,
  'FreqFixedMul': 3,
};

/// The range [spec] gives its parameter.
AbletonRange _rangeOf(ParameterSpec spec) => switch (spec) {
  NumberSpec(:final name, :final min, :final max) => (
    name: name,
    min: min,
    max: max,
    whole: false,
  ),
  IntegerSpec(:final name, :final min, :final max) => (
    name: name,
    min: min.toDouble(),
    max: max.toDouble(),
    whole: true,
  ),
  SwitchSpec(:final name) => (name: name, min: 0, max: 1, whole: true),
  ChoiceSpec(:final name, :final options) => (
    name: name,
    min: 0,
    max: options.length - 1,
    whole: true,
  ),
  IndexSpec(:final name, :final count) => (
    name: name,
    min: 0,
    max: count - 1,
    whole: true,
  ),
};

/// Drift's parameters in `le_drift_param` order, each with the range the
/// engine clamps it to (and whether it steps in whole numbers).
const List<AbletonRange> _driftParameters = [
  (name: 'Oscillator1_Type', min: 0, max: 6, whole: true),
  (name: 'Oscillator1_Shape', min: 0, max: 1, whole: false),
  (name: 'Oscillator1_ShapeMod', min: -1, max: 1, whole: false),
  (name: 'Oscillator1_ShapeModSource', min: 0, max: 7, whole: true),
  (name: 'Oscillator1_Transpose', min: -2, max: 3, whole: true),
  (name: 'Oscillator2_Type', min: 0, max: 4, whole: true),
  (name: 'Oscillator2_Detune', min: -7, max: 7, whole: false),
  (name: 'Oscillator2_Transpose', min: -3, max: 2, whole: true),
  (name: 'Mixer_OscillatorGain1', min: 0, max: 1.995268, whole: false),
  (name: 'Mixer_OscillatorOn1', min: 0, max: 1, whole: true),
  (name: 'Mixer_OscillatorGain2', min: 0, max: 1.995268, whole: false),
  (name: 'Mixer_OscillatorOn2', min: 0, max: 1, whole: true),
  (name: 'Mixer_NoiseLevel', min: 0, max: 1.995268, whole: false),
  (name: 'Mixer_NoiseOn', min: 0, max: 1, whole: true),
  (name: 'Filter_Type', min: 0, max: 1, whole: true),
  (name: 'Filter_Frequency', min: 20, max: 20000, whole: false),
  (name: 'Filter_Resonance', min: 0, max: 1.01, whole: false),
  (name: 'Filter_Tracking', min: 0, max: 1, whole: false),
  (name: 'Filter_HiPassFrequency', min: 10, max: 20480, whole: false),
  (name: 'Filter_ModSource1', min: 0, max: 7, whole: true),
  (name: 'Filter_ModAmount1', min: -1, max: 1, whole: false),
  (name: 'Filter_ModSource2', min: 0, max: 7, whole: true),
  (name: 'Filter_ModAmount2', min: -1, max: 1, whole: false),
  (name: 'Filter_OscillatorThrough1', min: 0, max: 1, whole: true),
  (name: 'Filter_OscillatorThrough2', min: 0, max: 1, whole: true),
  (name: 'Filter_NoiseThrough', min: 0, max: 1, whole: true),
  (name: 'Envelope1_Attack', min: 0, max: 60, whole: false),
  (name: 'Envelope1_Decay', min: 0.005, max: 60, whole: false),
  (name: 'Envelope1_Sustain', min: 0, max: 1, whole: false),
  (name: 'Envelope1_Release', min: 0.01, max: 60, whole: false),
  (name: 'Envelope2_Attack', min: 0, max: 60, whole: false),
  (name: 'Envelope2_Decay', min: 0.005, max: 60, whole: false),
  (name: 'Envelope2_Sustain', min: 0, max: 1, whole: false),
  (name: 'Envelope2_Release', min: 0.01, max: 60, whole: false),
  (name: 'Global_Envelope2Mode', min: 0, max: 1, whole: true),
  (name: 'CyclingEnvelope_Mode', min: 0, max: 3, whole: true),
  (name: 'CyclingEnvelope_Rate', min: 0.17, max: 1700, whole: false),
  (name: 'CyclingEnvelope_Ratio', min: 0.25, max: 16, whole: false),
  (name: 'CyclingEnvelope_Time', min: 0.1, max: 60, whole: false),
  (name: 'CyclingEnvelope_SyncedRate', min: 0, max: 21, whole: true),
  (name: 'CyclingEnvelope_MidPoint', min: 0, max: 1, whole: false),
  (name: 'CyclingEnvelope_Hold', min: 0, max: 1, whole: false),
  (name: 'Lfo_Mode', min: 0, max: 3, whole: true),
  (name: 'Lfo_Shape', min: 0, max: 8, whole: true),
  (name: 'Lfo_Rate', min: 0.17, max: 1700, whole: false),
  (name: 'Lfo_Ratio', min: 0.25, max: 16, whole: false),
  (name: 'Lfo_Time', min: 0.1, max: 60, whole: false),
  (name: 'Lfo_SyncedRate', min: 0, max: 21, whole: true),
  (name: 'Lfo_Amount', min: 0, max: 1, whole: false),
  (name: 'Lfo_ModSource', min: 0, max: 7, whole: true),
  (name: 'Lfo_ModAmount', min: -1, max: 1, whole: false),
  (name: 'Lfo_Retrigger', min: 0, max: 1, whole: true),
  (name: 'PitchModulation_Source1', min: 0, max: 7, whole: true),
  (name: 'PitchModulation_Amount1', min: -1, max: 1, whole: false),
  (name: 'PitchModulation_Source2', min: 0, max: 7, whole: true),
  (name: 'PitchModulation_Amount2', min: -1, max: 1, whole: false),
  (name: 'ModulationMatrix_Source1', min: 0, max: 7, whole: true),
  (name: 'ModulationMatrix_Target1', min: 0, max: 11, whole: true),
  (name: 'ModulationMatrix_Amount1', min: -1, max: 1, whole: false),
  (name: 'ModulationMatrix_Source2', min: 0, max: 7, whole: true),
  (name: 'ModulationMatrix_Target2', min: 0, max: 11, whole: true),
  (name: 'ModulationMatrix_Amount2', min: -1, max: 1, whole: false),
  (name: 'ModulationMatrix_Source3', min: 0, max: 7, whole: true),
  (name: 'ModulationMatrix_Target3', min: 0, max: 11, whole: true),
  (name: 'ModulationMatrix_Amount3', min: -1, max: 1, whole: false),
  (name: 'Global_VoiceMode', min: 0, max: 3, whole: true),
  (name: 'Global_VoiceCount', min: 0, max: 4, whole: true),
  (name: 'Global_MonoVoiceDepth', min: 0, max: 1, whole: false),
  (name: 'Global_StereoVoiceDepth', min: 0, max: 1, whole: false),
  (name: 'Global_UnisonVoiceDepth', min: 0, max: 1, whole: false),
  (name: 'Global_DriftDepth', min: 0, max: 1, whole: false),
  (name: 'Global_Glide', min: 0, max: 2, whole: false),
  (name: 'Global_Legato', min: 0, max: 1, whole: true),
  (name: 'Global_PitchBendRange', min: 0, max: 12, whole: true),
  (name: 'Global_VolVelMod', min: 0, max: 1, whole: false),
  (name: 'Global_Volume', min: 0, max: 1, whole: false),
  (name: 'Global_Transpose', min: -48, max: 48, whole: true),
  (name: 'Global_ResetOscillatorPhase', min: 0, max: 1, whole: true),
  (name: 'Global_HiQuality', min: 0, max: 1, whole: true),
  (name: 'Global_SerialNumber', min: 0, max: 8388607, whole: true),
];

/// The parameter as [spec] types it, over the engine's [range], starting at
/// [defaultValue].
AbletonParameter _parameterOf(
  ParameterSpec spec,
  AbletonRange range,
  double defaultValue,
) => AbletonParameter(
  name: range.name,
  kind: switch (spec) {
    SwitchSpec() => AbletonParameterKind.toggle,
    ChoiceSpec() => AbletonParameterKind.choice,
    _ when range.whole => AbletonParameterKind.integer,
    _ => AbletonParameterKind.number,
  },
  min: range.min,
  max: range.max,
  defaultValue: settleIn(range, defaultValue),
  options: spec is ChoiceSpec ? spec.options : const [],
);
