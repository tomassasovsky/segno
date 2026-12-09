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
  const new({
    required this.engine,
    required this.schema,
    required this.parameters,
    this.fixed = const {},
  });

  /// The engine device a slot plays.
  final InstrumentDevice engine;

  /// Types and checks the device's presets.
  final DeviceSchema schema;

  /// Every parameter the engine takes, by its name in the preset, in the
  /// engine's order, each with the range the engine clamps it to.
  final List<AbletonRange> parameters;

  /// Parameters kept as the preset stores them and never offered for
  /// editing (Drift's serial number, which seeds its randomness).
  final Set<String> fixed;

  /// [sound]'s values in the engine's order, each kept in its range, or
  /// null when they are not exactly this device's parameters (one missing,
  /// or one it does not have): the build cannot play them as stored.
  List<double>? engineValues(AbletonSound sound) {
    if (sound.values.length != parameters.length) return null;
    final values = <double>[];
    for (final range in parameters) {
      final value = sound.values[range.name];
      if (value == null || !value.isFinite) return null;
      values.add(settleIn(range, value));
    }
    return values;
  }

  /// The parameters for an editor, in the engine's order, with the
  /// engine's ranges; [fixed] ones left out.
  List<AbletonParameter> get editable {
    final specs = {for (final spec in schema.parameters) spec.name: spec};
    return List.unmodifiable([
      for (final range in parameters)
        if (!fixed.contains(range.name))
          _parameterOf(specs[range.name]!, range),
    ]);
  }

  /// [preset]'s sound, or null when the preset does not store every
  /// parameter the engine takes in a form the schema reads, as a finite
  /// number. The values are the stored ones, as written: [engineValues]
  /// keeps each in the engine's range when it is sent.
  AbletonSound? soundOf(AbletonPreset preset) {
    if (preset.kind != PresetKind.device || preset.device != schema.device) {
      return null;
    }
    final typed = schema.read(preset).values;
    final values = <String, double>{};
    for (final range in parameters) {
      final raw = preset.values[range.name]?.raw;
      final value = switch (raw) {
        'true' => 1.0,
        'false' => 0.0,
        null => null,
        _ => double.tryParse(raw),
      };
      if (!typed.containsKey(range.name) || value == null || !value.isFinite) {
        return null;
      }
      values[range.name] = value;
    }
    return AbletonSound(
      device: schema.device,
      presetName: preset.name,
      values: Map.unmodifiable(values),
    );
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
});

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

/// The parameter as [spec] types it, over the engine's [range].
AbletonParameter _parameterOf(ParameterSpec spec, AbletonRange range) =>
    AbletonParameter(
      name: range.name,
      kind: switch (spec) {
        SwitchSpec() => AbletonParameterKind.toggle,
        ChoiceSpec() => AbletonParameterKind.choice,
        _ when range.whole => AbletonParameterKind.integer,
        _ => AbletonParameterKind.number,
      },
      min: range.min,
      max: range.max,
      options: spec is ChoiceSpec ? spec.options : const [],
    );
