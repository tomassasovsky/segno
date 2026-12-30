import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:ableton_preset/src/device_schema.dart';
import 'package:ableton_preset/src/sampler_schema.dart';

/// Drum Sampler's element name in a preset.
const drumSamplerDevice = 'DrumCell';

/// The setting of Drum Sampler's sample Segno's device takes: the slot it
/// sits in, always the first.
const drumSamplerZoneParameters = <ParameterSpec>[IntegerSpec('Slot', 0, 0)];

/// The sample [preset] (a Drum Sampler preset) plays, in the form of a
/// sample player's zone: its place ([samplerZonePlace]) and the settings
/// [drumSamplerZoneParameters] names. None when it holds no sample, or is a
/// preset of another device or a rack.
List<Map<String, StoredValue>> drumSamplerSamples(AbletonPreset preset) => [
  if (preset.kind == PresetKind.device && preset.device == drumSamplerDevice)
    if (preset.values['UserSample/Value/$samplerZonePlace'] case final place?)
      {samplerZonePlace: place, 'Slot': const StoredValue('0')},
];

/// Drum Sampler's parameters Segno plays, typed: the voice's gain, pitch,
/// velocity and modulation, its filter, envelope and the part of the sample
/// it plays; volume and pan; then the effect and the two settings of each of
/// its nine types, in the order Segno's device takes them. The sample is
/// read apart ([drumSamplerSamples]).
final class DrumSamplerSchema extends DeviceSchema {
  /// Drum Sampler's schema.
  const new() : super(device: drumSamplerDevice, parameters: _parameters);

  static const _parameters = <ParameterSpec>[
    NumberSpec('Voice_Gain', 0, 16),
    IntegerSpec('Voice_Transpose', -48, 48),
    NumberSpec('Voice_Detune', -0.5, 0.5),
    NumberSpec('Voice_VelocityToVolume', 0, 1),
    IndexSpec('Voice_ModulationSource', 2),
    IndexSpec('Voice_ModulationTarget', 6),
    NumberSpec('Voice_ModulationAmount', -1, 1),
    SwitchSpec('Voice_Filter_On'),
    NumberSpec('Voice_Filter_Frequency', 30, 22000),
    NumberSpec('Voice_Filter_Resonance', 0, 0.8999999762),
    IndexSpec('Voice_Filter_Type', 4),
    NumberSpec('Voice_Filter_PeakGain', 0.2511886358, 3.9810717106),
    NumberSpec('Voice_Envelope_Attack', 0.00009999999747, 20),
    NumberSpec('Voice_Envelope_Hold', 0.001000000047, 60),
    NumberSpec('Voice_Envelope_Decay', 0.001000000047, 60),
    IndexSpec('Voice_Envelope_Mode', 2),
    NumberSpec('Voice_PlaybackStart', 0, 1),
    NumberSpec('Voice_PlaybackLength', 0, 1),
    NumberSpec('Volume', -36, 36),
    NumberSpec('Pan', -1, 1),
    SwitchSpec('Effect_On'),
    IndexSpec('Effect_Type', 9),
    NumberSpec('Effect_StretchFactor', 1, 20),
    NumberSpec('Effect_StretchGrainSize', 0.0049999999, 0.3000000119),
    NumberSpec('Effect_LoopOffset', 0, 1),
    NumberSpec('Effect_LoopLength', 0.0099999998, 0.5),
    NumberSpec('Effect_PitchEnvelopeAmount', -1, 1),
    NumberSpec('Effect_PitchEnvelopeDecay', 0.0049999999, 2),
    NumberSpec('Effect_PunchAmount', 0, 1),
    NumberSpec('Effect_PunchTime', 0.0599999987, 1),
    NumberSpec('Effect_EightBitResamplingRate', 1000, 30000),
    NumberSpec('Effect_EightBitFilterDecay', 0.0099999998, 5),
    NumberSpec('Effect_FmAmount', 0, 1),
    NumberSpec('Effect_FmFrequency', 10, 4500),
    NumberSpec('Effect_RingModAmount', 0, 1),
    NumberSpec('Effect_RingModFrequency', 1, 5000),
    NumberSpec('Effect_SubOscAmount', 0, 1),
    NumberSpec('Effect_SubOscFrequency', 30, 120),
    NumberSpec('Effect_NoiseAmount', 0, 1),
    NumberSpec('Effect_NoiseFrequency', 180, 15000),
  ];
}
