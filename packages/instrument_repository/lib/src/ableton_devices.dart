import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/models/ableton_parameter.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:segno_engine/segno_engine.dart' show InstrumentDevice;

/// A Live device this build plays from its presets: the engine device, the
/// schema that types its presets, and its parameters by preset name in the
/// engine's order.
final class AbletonDeviceTable {
  /// A device table.
  const new({
    required this.engine,
    required this.schema,
    required this.parameters,
  });

  /// The engine device a slot plays.
  final InstrumentDevice engine;

  /// Types and checks the device's presets.
  final DeviceSchema schema;

  /// Every parameter the engine takes, by its name in the preset, in the
  /// engine's order.
  final List<String> parameters;

  /// [sound]'s values in the engine's order, or null when they are not
  /// exactly this device's parameters (one missing, or one it does not
  /// have): the build cannot play them as stored.
  List<double>? engineValues(AbletonSound sound) {
    if (sound.values.length != parameters.length) return null;
    final values = <double>[];
    for (final name in parameters) {
      final value = sound.values[name];
      if (value == null || !value.isFinite) return null;
      values.add(value);
    }
    return values;
  }

  /// The parameters for an editor, in the engine's order.
  List<AbletonParameter> get editable {
    final specs = {for (final spec in schema.parameters) spec.name: spec};
    return List.unmodifiable([
      for (final name in parameters) _parameterOf(specs[name]!),
    ]);
  }

  /// [preset]'s sound, or null when the preset does not store every
  /// parameter the engine takes in a form the schema reads. The values are
  /// the stored ones, unconverted: the engine clamps each to its range.
  AbletonSound? soundOf(AbletonPreset preset) {
    if (preset.kind != PresetKind.device || preset.device != schema.device) {
      return null;
    }
    final typed = schema.read(preset).values;
    final values = <String, double>{};
    for (final name in parameters) {
      final raw = preset.values[name]?.raw;
      final value = switch (raw) {
        'true' => 1.0,
        'false' => 0.0,
        null => null,
        _ => double.tryParse(raw),
      };
      if (!typed.containsKey(name) || value == null || !value.isFinite) {
        return null;
      }
      values[name] = value;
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
  ),
});

/// Drift's parameters in `le_drift_param` order.
const _driftParameters = [
  'Oscillator1_Type',
  'Oscillator1_Shape',
  'Oscillator1_ShapeMod',
  'Oscillator1_ShapeModSource',
  'Oscillator1_Transpose',
  'Oscillator2_Type',
  'Oscillator2_Detune',
  'Oscillator2_Transpose',
  'Mixer_OscillatorGain1',
  'Mixer_OscillatorOn1',
  'Mixer_OscillatorGain2',
  'Mixer_OscillatorOn2',
  'Mixer_NoiseLevel',
  'Mixer_NoiseOn',
  'Filter_Type',
  'Filter_Frequency',
  'Filter_Resonance',
  'Filter_Tracking',
  'Filter_HiPassFrequency',
  'Filter_ModSource1',
  'Filter_ModAmount1',
  'Filter_ModSource2',
  'Filter_ModAmount2',
  'Filter_OscillatorThrough1',
  'Filter_OscillatorThrough2',
  'Filter_NoiseThrough',
  'Envelope1_Attack',
  'Envelope1_Decay',
  'Envelope1_Sustain',
  'Envelope1_Release',
  'Envelope2_Attack',
  'Envelope2_Decay',
  'Envelope2_Sustain',
  'Envelope2_Release',
  'Global_Envelope2Mode',
  'CyclingEnvelope_Mode',
  'CyclingEnvelope_Rate',
  'CyclingEnvelope_Ratio',
  'CyclingEnvelope_Time',
  'CyclingEnvelope_SyncedRate',
  'CyclingEnvelope_MidPoint',
  'CyclingEnvelope_Hold',
  'Lfo_Mode',
  'Lfo_Shape',
  'Lfo_Rate',
  'Lfo_Ratio',
  'Lfo_Time',
  'Lfo_SyncedRate',
  'Lfo_Amount',
  'Lfo_ModSource',
  'Lfo_ModAmount',
  'Lfo_Retrigger',
  'PitchModulation_Source1',
  'PitchModulation_Amount1',
  'PitchModulation_Source2',
  'PitchModulation_Amount2',
  'ModulationMatrix_Source1',
  'ModulationMatrix_Target1',
  'ModulationMatrix_Amount1',
  'ModulationMatrix_Source2',
  'ModulationMatrix_Target2',
  'ModulationMatrix_Amount2',
  'ModulationMatrix_Source3',
  'ModulationMatrix_Target3',
  'ModulationMatrix_Amount3',
  'Global_VoiceMode',
  'Global_VoiceCount',
  'Global_MonoVoiceDepth',
  'Global_StereoVoiceDepth',
  'Global_UnisonVoiceDepth',
  'Global_DriftDepth',
  'Global_Glide',
  'Global_Legato',
  'Global_PitchBendRange',
  'Global_VolVelMod',
  'Global_Volume',
  'Global_Transpose',
  'Global_ResetOscillatorPhase',
  'Global_HiQuality',
  'Global_SerialNumber',
];

/// The parameter as [spec] types it.
AbletonParameter _parameterOf(ParameterSpec spec) => switch (spec) {
  NumberSpec(:final name, :final min, :final max) => AbletonParameter(
    name: name,
    kind: AbletonParameterKind.number,
    min: min,
    max: max,
  ),
  IntegerSpec(:final name, :final min, :final max) => AbletonParameter(
    name: name,
    kind: AbletonParameterKind.integer,
    min: min.toDouble(),
    max: max.toDouble(),
  ),
  SwitchSpec(:final name) => AbletonParameter(
    name: name,
    kind: AbletonParameterKind.toggle,
    min: 0,
    max: 1,
  ),
  ChoiceSpec(:final name, :final options) => AbletonParameter(
    name: name,
    kind: AbletonParameterKind.choice,
    min: 0,
    max: options.length - 1.0,
    options: options,
  ),
};
