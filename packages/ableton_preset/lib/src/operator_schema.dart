// cspell:words Portamento Retrigger

import 'package:ableton_preset/src/device_schema.dart';

/// How many harmonics each of Operator's drawn waves stores.
const operatorHarmonics = 64;

/// Every parameter Segno's Operator plays, typed: four operators with their
/// envelopes and drawn harmonics, then the device's own, its LFO, pitch
/// envelope, filter, shaper and MIDI routes. Times are stored in ms, pitches
/// in semitones, the rest in the units of Operator's own controls.
///
/// The parameters are in the order Segno's device takes them, each over the
/// range it keeps. What else a preset stores (the device's own On switch, how
/// Live draws it) is not here, so reading one lists it as unmapped.
final class OperatorSchema extends DeviceSchema {
  /// Operator's schema.
  new() : super(device: 'Operator', parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      for (var i = 0; i < 4; i++) ...[
        SwitchSpec('Operator.$i/IsOn'),
        IndexSpec('Operator.$i/WaveForm', 23),
        NumberSpec('Operator.$i/Volume', 0, 1),
        IntegerSpec('Operator.$i/Tune/Coarse', 0, 48),
        NumberSpec('Operator.$i/Tune/Fine', 0, 1000),
        SwitchSpec('Operator.$i/Tune/FixedFrequencyOn'),
        NumberSpec('Operator.$i/Tune/FixedFrequency', 1, 2000),
        IndexSpec('Operator.$i/Tune/FixedFrequencyMulti', 6),
        NumberSpec('Operator.$i/Tune/VelCoarseScale', -100, 100),
        SwitchSpec('Operator.$i/Tune/VelCoarseScaleQuantized'),
        NumberSpec('Operator.$i/Phase', 0, 100),
        SwitchSpec('Operator.$i/Retrigger'),
        SwitchSpec('Operator.$i/LfoOn'),
        SwitchSpec('Operator.$i/PitchEnvOn'),
        NumberSpec('Operator.$i/VelScale', -100, 100),
        NumberSpec('Operator.$i/KeyScale', -100, 100),
        NumberSpec('Operator.$i/Feedback', 0, 100),
        ..._envelope('Operator.$i/Envelope'),
        IndexSpec('Operator.$i/UserHarmonics/NumHarmonics', 3),
        IndexSpec('Operator.$i/UserHarmonics/ExpansionMode', 6),
        SwitchSpec('Operator.$i/UserHarmonics/Normalize'),
        for (var harmonic = 0; harmonic < operatorHarmonics; harmonic++)
          NumberSpec('Operator.$i/UserHarmonics/Harmonics.$harmonic', 0, 1),
      ],
      const IndexSpec('Globals/Algorithm', 11),
      const IndexSpec('Globals/NumVoices', 16),
      const SwitchSpec('Globals/RetriggerMode'),
      const SwitchSpec('Globals/Interpolation'),
      const SwitchSpec('Globals/AntiAlias'),
      const IntegerSpec('Globals/Transpose', -48, 48),
      const IntegerSpec('Globals/PitchBendRange', 0, 24),
      const NumberSpec('Globals/Volume', 0, 1.9952624),
      const NumberSpec('Globals/Panorama', -1, 1),
      const NumberSpec('Globals/PanoramaKeyScale', 0, 100),
      const NumberSpec('Globals/PanoramaRndScale', 0, 100),
      const NumberSpec('Globals/Tone', 0, 1),
      const NumberSpec('Globals/SpreadAmount', 0, 100),
      const SwitchSpec('Globals/PortamentoOn'),
      const NumberSpec('Globals/PortamentoTime', 0.1, 10000),
      const SwitchSpec('Lfo/LfoOn'),
      const IndexSpec('Lfo/LfoType', 7),
      const IndexSpec('Lfo/LfoRange', 3),
      const NumberSpec('Lfo/LfoRate', 0, 127),
      const IndexSpec('Lfo/LfoRateSynced', 15),
      const NumberSpec('Lfo/LfoRateKeyScale', 0, 1),
      const SwitchSpec('Lfo/LfoRetrigger'),
      const NumberSpec('Lfo/LfoAmount', 0, 1),
      const NumberSpec('Lfo/LfoAmountA', 0, 100),
      const NumberSpec('Lfo/LfoAmountVelScale', -1, 1),
      const SwitchSpec('Lfo/LfoPitchEnvOn'),
      const IndexSpec('Lfo/ModDst/Connection', 24),
      const NumberSpec('Lfo/ModDst/Amount', -100, 100),
      ..._envelope('Lfo/LfoEnv'),
      const SwitchSpec('PitchEnv/PitchEnvOn'),
      const NumberSpec('PitchEnv/PitchEnv/EnvelopeAmount', -1, 1),
      const NumberSpec('PitchEnv/PitchEnvAmountA', 0, 100),
      const IndexSpec('PitchEnv/ModDst/Connection', 24),
      const NumberSpec('PitchEnv/ModDst/Amount', -100, 100),
      ..._envelope('PitchEnv/PitchEnv', lowest: -48, highest: 48),
      const NumberSpec('EnvScale/EnvTime', -100, 100),
      const NumberSpec('EnvScale/EnvTimeKeyScale', -100, 100),
      const SwitchSpec('EnvScale/EnvTimeIncludeAttack'),
      const SwitchSpec('Filter/OnOff'),
      const IndexSpec('Filter/Type', 5),
      const IndexSpec('Filter/CircuitLpHp', 5),
      const IndexSpec('Filter/CircuitBpNoMo', 2),
      const SwitchSpec('Filter/Slope'),
      const NumberSpec('Filter/Frequency', 30, 18500),
      const NumberSpec('Filter/Resonance', 0, 1.25),
      const NumberSpec('Filter/Morph', 0, 1),
      const NumberSpec('Filter/Drive', 0, 24),
      const NumberSpec('Filter/FrequencyVelScale', -100, 100),
      const NumberSpec('Filter/FrequencyKeyScale', -200, 100),
      const NumberSpec('Filter/EnvelopeAmount', -100, 100),
      const SwitchSpec('Filter/LfoOn'),
      ..._envelope('Filter/Envelope'),
      const IndexSpec('Shaper/Type', 5),
      const NumberSpec('Shaper/DryWet', 0, 100),
      const NumberSpec('Shaper/Drive', -12, 12),
      const IntegerSpec('MidiCtrl/NeutralKey', 0, 127),
      // Velocity, key, and the three MIDI controls, each to two targets.
      for (final source in const [
        'VelDst',
        'KeyDst',
        'MidiCtrl.0',
        'MidiCtrl.1',
        'MidiCtrl.2',
      ])
        for (var i = 0; i < 2; i++) ...[
          IndexSpec('MidiCtrl/$source/ModConnections.$i/Connection', 24),
          NumberSpec('MidiCtrl/$source/ModConnections.$i/Amount', -100, 100),
        ],
    ],
  );

  /// The envelope at [path]: times in ms, levels over [lowest]..[highest]
  /// (linear gain, or semitones for the pitch envelope).
  static List<ParameterSpec> _envelope(
    String path, {
    double lowest = 0,
    double highest = 1,
  }) => [
    NumberSpec('$path/AttackTime', 0.1, 20000),
    NumberSpec('$path/AttackLevel', lowest, highest),
    NumberSpec('$path/AttackSlope', -1, 1),
    NumberSpec('$path/DecayTime', 1, 60000),
    NumberSpec('$path/DecayLevel', lowest, highest),
    NumberSpec('$path/DecaySlope', -1, 1),
    NumberSpec('$path/SustainLevel', lowest, highest),
    NumberSpec('$path/ReleaseTime', 1, 60000),
    NumberSpec('$path/ReleaseLevel', lowest, highest),
    NumberSpec('$path/ReleaseSlope', -1, 1),
    IndexSpec('$path/LoopMode', 5),
    NumberSpec('$path/LoopTime', 0.2, 20000),
    IndexSpec('$path/RepeatTime', 15),
    NumberSpec('$path/TimeVelScale', -100, 100),
  ];
}
