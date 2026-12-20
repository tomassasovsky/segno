// cspell:words Wavetable Wavetables

import 'package:ableton_preset/src/device_schema.dart';

/// Where a Wavetable preset stores its matrix: one connection per target,
/// named for the target.
const wavetableConnections = 'ModulationConnections';

/// How many sources each of Wavetable's matrix targets has an amount from.
const wavetableSources = 13;

/// What Wavetable's matrix modulates, in the order Segno's device takes them.
final List<String> wavetableTargets = List.unmodifiable([
  for (final osc in ['Voice_Oscillator1', 'Voice_Oscillator2']) ...[
    '${osc}_Pitch_PitchModulation',
    '${osc}_Wavetables_WavePosition',
    '${osc}_Effects_Effect1',
    '${osc}_Effects_Effect2',
    '${osc}_Pan',
    '${osc}_Gain',
  ],
  'Voice_SubOscillator_Tone',
  'Voice_SubOscillator_Gain',
  for (final filter in ['Voice_Filter1', 'Voice_Filter2']) ...[
    '${filter}_Frequency',
    '${filter}_Resonance',
    '${filter}_Drive',
    '${filter}_Morph',
  ],
  'Voice_Modulators_AmpEnvelope_Times_Attack',
  'Voice_Modulators_AmpEnvelope_Times_Decay',
  'Voice_Modulators_AmpEnvelope_Times_Release',
  'Voice_Modulators_AmpEnvelope_Sustain',
  for (final env in ['Envelope2', 'Envelope3']) ...[
    'Voice_Modulators_${env}_Times_Attack',
    'Voice_Modulators_${env}_Times_Decay',
    'Voice_Modulators_${env}_Times_Release',
    'Voice_Modulators_${env}_Values_Initial',
    'Voice_Modulators_${env}_Values_Peak',
    'Voice_Modulators_${env}_Values_Sustain',
    'Voice_Modulators_${env}_Values_Final',
  ],
  for (final lfo in ['Lfo1', 'Lfo2']) ...[
    'Voice_Modulators_${lfo}_Shape_Amount',
    'Voice_Modulators_${lfo}_Shape_Shaping',
    'Voice_Modulators_${lfo}_Time_UnifiedRateModulation',
  ],
  'Voice_Modulators_TimeScale',
  'Voice_Modulators_Amount',
  'Voice_Unison_Amount',
  'Voice_Global_AmpModulation',
  'Voice_Global_PitchModulation',
  'Voice_Global_Glide',
]);

/// The settings that name a Wavetable oscillator's wavetable: one of Live's
/// own by its name, in the order of the oscillators.
const wavetableNames = ['SpriteName1', 'SpriteName2'];

/// Every parameter Segno's Wavetable plays, typed. Its presets store it as
/// `InstrumentVector`: two oscillators, a sub oscillator, two filters, three
/// envelopes, two LFOs, the device's own parameters, and the matrix, an
/// amount -1..1 from each of 13 sources to each target. Times are stored in
/// seconds, frequencies in Hz, and choices by index.
///
/// The parameters are in the order Segno's device takes them, each over the
/// range it keeps. The wavetables themselves are named by [wavetableNames],
/// which are text, not parameters.
final class WavetableSchema extends DeviceSchema {
  /// Wavetable's schema.
  new() : super(device: 'InstrumentVector', parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      for (final osc in ['Voice_Oscillator1', 'Voice_Oscillator2']) ...[
        SwitchSpec('${osc}_On'),
        IntegerSpec('${osc}_Pitch_Transpose', -24, 24),
        NumberSpec('${osc}_Pitch_Detune', -0.5, 0.5),
        NumberSpec('${osc}_Wavetables_WavePosition', 0, 1),
        IndexSpec('${osc}_Effects_EffectMode', 4),
        NumberSpec('${osc}_Effects_Effect1', -1, 1),
        NumberSpec('${osc}_Effects_Effect2', 0, 1),
        NumberSpec('${osc}_Pan', -1, 1),
        NumberSpec('${osc}_Gain', 0, 1),
      ],
      const SwitchSpec('Voice_SubOscillator_On'),
      const NumberSpec('Voice_SubOscillator_Tone', 0, 1),
      const NumberSpec('Voice_SubOscillator_Gain', 0, 1),
      const IntegerSpec('Voice_SubOscillator_Transpose', 0, 2),
      for (final filter in ['Voice_Filter1', 'Voice_Filter2']) ...[
        SwitchSpec('${filter}_On'),
        IndexSpec('${filter}_Type', 5),
        IndexSpec('${filter}_CircuitLpHp', 5),
        IndexSpec('${filter}_CircuitBpNoMo', 2),
        IndexSpec('${filter}_Slope', 2),
        NumberSpec('${filter}_Frequency', 19.9999981, 20479.998),
        NumberSpec('${filter}_Resonance', 0, 1.25),
        NumberSpec('${filter}_Drive', 0, 24),
        NumberSpec('${filter}_Morph', 0, 1),
      ],
      ..._times('Voice_Modulators_AmpEnvelope'),
      const NumberSpec('Voice_Modulators_AmpEnvelope_Sustain', 0, 1),
      const IndexSpec('Voice_Modulators_AmpEnvelope_LoopMode', 3),
      for (final env in ['Envelope2', 'Envelope3']) ...[
        ..._times('Voice_Modulators_$env'),
        NumberSpec('Voice_Modulators_${env}_Values_Initial', 0, 1),
        NumberSpec('Voice_Modulators_${env}_Values_Peak', 0, 1),
        NumberSpec('Voice_Modulators_${env}_Values_Sustain', 0, 1),
        NumberSpec('Voice_Modulators_${env}_Values_Final', 0, 1),
        IndexSpec('Voice_Modulators_${env}_LoopMode', 3),
      ],
      for (final lfo in ['Lfo1', 'Lfo2']) ...[
        SwitchSpec('Voice_Modulators_${lfo}_Retrigger'),
        IndexSpec('Voice_Modulators_${lfo}_Shape_Type', 5),
        NumberSpec('Voice_Modulators_${lfo}_Shape_Amount', 0, 1),
        NumberSpec('Voice_Modulators_${lfo}_Shape_Shaping', -1, 1),
        NumberSpec('Voice_Modulators_${lfo}_Shape_PhaseOffset', 0, 360),
        IndexSpec('Voice_Modulators_${lfo}_Time_Sync', 2),
        NumberSpec('Voice_Modulators_${lfo}_Time_Rate', 0.009999999776, 30),
        IndexSpec('Voice_Modulators_${lfo}_Time_SyncedRate', 22),
        NumberSpec('Voice_Modulators_${lfo}_Time_AttackTime', 0, 20),
      ],
      const NumberSpec('Voice_Modulators_TimeScale', -1, 1),
      const NumberSpec('Voice_Modulators_Amount', 0, 2),
      const IndexSpec('Voice_Unison_Mode', 7),
      const IntegerSpec('Voice_Unison_VoiceCount', 2, 8),
      const NumberSpec('Voice_Unison_Amount', 0, 1),
      const IntegerSpec('Voice_Global_Transpose', -48, 48),
      const IndexSpec('Voice_Global_FilterRouting', 3),
      const NumberSpec('Voice_Global_Glide', 0, 20),
      const NumberSpec('Volume', 0, 1),
      const IndexSpec('MonoPoly', 2),
      const IndexSpec('PolyVoices', 7),
      const SwitchSpec('HiQ'),
      for (final target in wavetableTargets)
        for (var source = 0; source < wavetableSources; source++)
          NumberSpec(
            '$wavetableConnections/$target/ModulationAmounts.$source',
            -1,
            1,
          ),
    ],
  );

  /// An envelope's three times, then their three slopes.
  static List<ParameterSpec> _times(String env) => [
    NumberSpec('${env}_Times_Attack', 0, 20),
    NumberSpec('${env}_Times_Decay', 0.001500000013, 20),
    NumberSpec('${env}_Times_Release', 0.001500000013, 20),
    NumberSpec('${env}_Slopes_Attack', -1, 1),
    NumberSpec('${env}_Slopes_Decay', -1, 1),
    NumberSpec('${env}_Slopes_Release', -1, 1),
  ];
}
