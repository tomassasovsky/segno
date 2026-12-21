import 'package:ableton_preset/src/device_schema.dart';

/// Where a Meld preset stores its matrix: one connection per target, named
/// for the target.
const meldConnections = 'ModulationConnections';

/// How many sources each of Meld's matrix targets has an amount from.
const meldSources = 19;

/// What an engine's matrix modulates, in the order Segno's device takes them.
const meldTargets = [
  'Oscillator_Pitch_Detune',
  'Oscillator_Pitch_ContinuousPitchModulation',
  'Oscillator_Pitch_QuantizedPitchModulation',
  'Oscillator_Macro1',
  'Oscillator_Macro2',
  'Filter_Frequency',
  'Filter_Macro1',
  'Filter_Macro2',
  'Lfo1_UnifiedRateModulation',
  'Lfo1_GeneratorMacro1',
  'Lfo1_GeneratorMacro2',
  'Lfo1_Transformer1Macro',
  'Lfo1_Transformer2Macro',
  'Lfo2_UnifiedRateModulation',
  'AmpEnvelope_Times_Attack',
  'AmpEnvelope_Times_Decay',
  'AmpEnvelope_Times_Release',
  'AmpEnvelope_Sustain',
  'FilterEnvelope_Times_Attack',
  'FilterEnvelope_Times_Decay',
  'FilterEnvelope_Times_Release',
  'FilterEnvelope_Values_Sustain',
  'ToneFilter',
  'Pan',
  'AmpModulation',
];

/// Every parameter Segno's Meld plays, typed. Its presets store it as
/// `InstrumentMeld`: two engines, the device's own parameters, and the matrix,
/// an amount -1..1 from each source to each of an engine's targets. Times are
/// stored in seconds, frequencies in Hz, and choices by index.
///
/// The parameters are in the order Segno's device takes them, each over the
/// range it keeps. What else a preset stores (the device's own On switch, how
/// Live draws it) is not here, so reading one lists it as unmapped.
final class MeldSchema extends DeviceSchema {
  /// Meld's schema.
  new() : super(device: 'InstrumentMeld', parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      for (final engine in _engines) ...[
        SwitchSpec('${engine}_On'),
        IndexSpec('${engine}_Oscillator_OscillatorType', 25),
        NumberSpec('${engine}_Oscillator_Macro1', 0, 1),
        NumberSpec('${engine}_Oscillator_Macro2', 0, 1),
        SwitchSpec('${engine}_Oscillator_Pitch_Keytracking'),
        IntegerSpec('${engine}_Oscillator_Pitch_Transpose', -12, 12),
        IntegerSpec(
          '${engine}_Oscillator_Pitch_TransposeScaleDegrees',
          -48,
          48,
        ),
        IntegerSpec('${engine}_Oscillator_Pitch_TransposeOctaves', -3, 3),
        NumberSpec('${engine}_Oscillator_Pitch_Detune', -0.5, 0.5),
        SwitchSpec('${engine}_Oscillator_UseScale'),
        SwitchSpec('${engine}_Oscillator_Reset'),
        SwitchSpec('${engine}_Oscillator_ResetToVoiceOffset'),
        SwitchSpec('${engine}_Filter_On'),
        IndexSpec('${engine}_Filter_FilterType', 17),
        NumberSpec('${engine}_Filter_Frequency', 20, 20480),
        NumberSpec('${engine}_Filter_Macro1', 0, 1),
        NumberSpec('${engine}_Filter_Macro2', 0, 1),
        SwitchSpec('${engine}_Filter_UseScale'),
        IndexSpec('${engine}_Lfo1_GeneratorType', 6),
        IndexSpec('${engine}_Lfo1_Sync', 2),
        SwitchSpec('${engine}_Lfo1_Retrigger'),
        NumberSpec('${engine}_Lfo1_Rate', 0.01, 200),
        IndexSpec('${engine}_Lfo1_SyncedRate', 22),
        NumberSpec('${engine}_Lfo1_PhaseOffset', 0, 360),
        NumberSpec('${engine}_Lfo1_GeneratorMacro1', 0, 1),
        NumberSpec('${engine}_Lfo1_GeneratorMacro2', 0, 1),
        IndexSpec('${engine}_Lfo1_Transformer1Type', 19),
        NumberSpec('${engine}_Lfo1_Transformer1Macro', 0, 1),
        IndexSpec('${engine}_Lfo1_Transformer2Type', 19),
        NumberSpec('${engine}_Lfo1_Transformer2Macro', 0, 1),
        IndexSpec('${engine}_Lfo2_Waveform', 6),
        IndexSpec('${engine}_Lfo2_Sync', 2),
        SwitchSpec('${engine}_Lfo2_Retrigger'),
        NumberSpec('${engine}_Lfo2_Rate', 0.01, 200),
        IndexSpec('${engine}_Lfo2_SyncedRate', 22),
        NumberSpec('${engine}_Lfo2_PhaseOffset', 0, 360),
        NumberSpec('${engine}_AmpEnvelope_Times_Attack', 0, 40),
        NumberSpec('${engine}_AmpEnvelope_Times_Decay', 0.0015, 40),
        NumberSpec('${engine}_AmpEnvelope_Times_Release', 0.0015, 40),
        NumberSpec('${engine}_AmpEnvelope_Slopes_Attack', -1, 1),
        NumberSpec('${engine}_AmpEnvelope_Slopes_Decay', -1, 1),
        NumberSpec('${engine}_AmpEnvelope_Slopes_Release', -1, 1),
        NumberSpec('${engine}_AmpEnvelope_Sustain', 0, 1),
        IndexSpec('${engine}_AmpEnvelope_LoopMode', 4),
        NumberSpec('${engine}_FilterEnvelope_Times_Attack', 0, 40),
        NumberSpec('${engine}_FilterEnvelope_Times_Decay', 0.0015, 40),
        NumberSpec('${engine}_FilterEnvelope_Times_Release', 0.0015, 40),
        NumberSpec('${engine}_FilterEnvelope_Values_Initial', 0, 1),
        NumberSpec('${engine}_FilterEnvelope_Values_Peak', 0, 1),
        NumberSpec('${engine}_FilterEnvelope_Values_Sustain', 0, 1),
        NumberSpec('${engine}_FilterEnvelope_Values_Final', 0, 1),
        NumberSpec('${engine}_FilterEnvelope_Slopes_Attack', -1, 1),
        NumberSpec('${engine}_FilterEnvelope_Slopes_Decay', -1, 1),
        NumberSpec('${engine}_FilterEnvelope_Slopes_Release', -1, 1),
        IndexSpec('${engine}_FilterEnvelope_LoopMode', 4),
        NumberSpec('${engine}_ToneFilter', -1, 1),
        NumberSpec('${engine}_Pan', -1, 1),
        NumberSpec('${engine}_Volume', -50, 24),
        IndexSpec('${engine}_GlideMode', 2),
        NumberSpec('${engine}_GlideTime', 0, 20),
      ],
      const NumberSpec('MeldVoice_Drive', 0, 1),
      const SwitchSpec('MeldVoice_LimiterOn'),
      const SwitchSpec('MeldVoice_LinkAmpEnvelopes'),
      const SwitchSpec('MeldVoice_LegacyEnvLoopBehaviour'),
      const SwitchSpec('MeldVoice_UseScale'),
      const NumberSpec('MeldVoice_VoiceSpreadAmount', 0, 1),
      const NumberSpec('MeldVoice_EngineBDelay', 0, 10),
      const IndexSpec('MonoPoly', 2),
      const IndexSpec('PolyVoices', 7),
      const IndexSpec('UnisonVoices', 3),
      const SwitchSpec('MonoLegato'),
      const NumberSpec('Volume', 0, 1.9952624),
      for (final engine in _engines)
        for (final target in meldTargets)
          for (var source = 0; source < meldSources; source++)
            NumberSpec(
              '$meldConnections/${engine}_$target/ModulationAmounts.$source',
              -1,
              1,
            ),
    ],
  );

  static const _engines = ['MeldVoice_EngineA', 'MeldVoice_EngineB'];
}
