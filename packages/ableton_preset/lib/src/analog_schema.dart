// cspell:words Controllee Portamento

import 'package:ableton_preset/src/device_schema.dart';

/// Every parameter Segno's Analog plays, typed. Its presets store it as
/// `UltraAnalog`: the device's own parameters, then two chains, each an
/// oscillator, a filter, an amplifier, an LFO and two envelopes. Knobs are
/// stored as positions 0..1, modulation amounts as -1..1, and choices by
/// index.
///
/// The parameters are in the order Segno's device takes them, each over the
/// range it keeps. What else a preset stores (the device's own On switch, how
/// Live draws it) is not here, so reading one lists it as unmapped.
final class AnalogSchema extends DeviceSchema {
  /// Analog's schema.
  new() : super(device: 'UltraAnalog', parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      const IndexSpec('Polyphony', 10),
      const NumberSpec('PitchBendRange', 0, 1),
      const NumberSpec('Volume', 0, 1),
      const IntegerSpec('PerNotePitchBendRange', 0, 48),
      const IndexSpec('ChannelPressureTarget1', 47),
      const NumberSpec('ChannelPressureAmount1', -1, 1),
      const IndexSpec('ChannelPressureTarget2', 47),
      const NumberSpec('ChannelPressureAmount2', -1, 1),
      const IndexSpec('MpeCC74Target1', 47),
      const NumberSpec('MpeCC74Amount1', -1, 1),
      const IndexSpec('MpeCC74Target2', 47),
      const NumberSpec('MpeCC74Amount2', -1, 1),
      const IntegerSpec('Octave', -3, 3),
      const IntegerSpec('Transpose', -12, 12),
      const NumberSpec('KeyboardFineTune', 0, 1),
      const SwitchSpec('KeyboardUnisonToggle'),
      const IndexSpec('KeyboardUnison', 2),
      const NumberSpec('KeyboardDetune', 0, 1),
      const NumberSpec('KeyboardUnisonDelay', 0, 1),
      const IndexSpec('KeyboardPriority', 3),
      const NumberSpec('KeyboardStretch', 0, 1),
      const NumberSpec('KeyboardError', 0, 1),
      const SwitchSpec('VibratoToggle'),
      const NumberSpec('VibratoSpeed', 0, 1),
      const NumberSpec('VibratoFadeIn', 0, 1),
      const NumberSpec('VibratoAmount', 0, 1),
      const NumberSpec('VibratoError', 0, 1),
      const NumberSpec('VibratoDelay', 0, 1),
      const NumberSpec('VibratoModWheel', 0, 1),
      const SwitchSpec('PortamentoToggle'),
      const NumberSpec('PortamentoTime', 0, 1),
      const IndexSpec('PortamentoMode', 2),
      const SwitchSpec('PortamentoLegato'),
      const SwitchSpec('NoiseToggle'),
      const NumberSpec('NoiseColor', 0, 1),
      const NumberSpec('NoiseBalance', 0, 1),
      const NumberSpec('NoiseLevel', 0, 1),
      for (final chain in ['SignalChain1', 'SignalChain2']) ...[
        SwitchSpec('$chain/OscillatorToggle'),
        IndexSpec('$chain/OscillatorWaveShape', 4),
        IntegerSpec('$chain/OscillatorOct', -3, 3),
        IntegerSpec('$chain/OscillatorSemi', -12, 12),
        IndexSpec('$chain/OscillatorMode', 2),
        NumberSpec('$chain/OscillatorEnvTime', 0, 1),
        NumberSpec('$chain/OscillatorDetune', 0, 1),
        NumberSpec('$chain/OscillatorModulation1', 0, 1),
        NumberSpec('$chain/OscillatorPulseWidth', 0, 1),
        NumberSpec('$chain/OscillatorSubAmount', 0, 1),
        NumberSpec('$chain/OscillatorBalance', 0, 1),
        NumberSpec('$chain/OscillatorEnvAmount', -1, 1),
        NumberSpec('$chain/OscillatorLFOModPitch', -1, 1),
        NumberSpec('$chain/OscillatorLFOModPW', -1, 1),
        NumberSpec('$chain/OscillatorLevel', 0, 1),
        SwitchSpec('$chain/FilterToggle'),
        IndexSpec('$chain/FilterType', 10),
        IndexSpec('$chain/FilterDrive', 7),
        NumberSpec('$chain/FilterKbdCutoffMod', -1, 1),
        NumberSpec('$chain/FilterCutoffFrequency', 0, 1),
        NumberSpec('$chain/FilterKbdQMod', -1, 1),
        NumberSpec('$chain/FilterQFactor', 0, 1),
        NumberSpec('$chain/FilterLFOCutoffMod', -1, 1),
        NumberSpec('$chain/FilterEnvCutoffMod', -1, 1),
        NumberSpec('$chain/FilterLFOQMod', -1, 1),
        NumberSpec('$chain/FilterEnvQMod', -1, 1),
        SwitchSpec('$chain/AmplifierToggle'),
        NumberSpec('$chain/AmplifierKbdAmpMod', -1, 1),
        NumberSpec('$chain/AmplifierLevel', 0, 1),
        NumberSpec('$chain/AmplifierKbdPanMod', -1, 1),
        NumberSpec('$chain/AmplifierPan', 0, 1),
        NumberSpec('$chain/AmplifierLFOAmpMod', -1, 1),
        NumberSpec('$chain/AmplifierLFOPanMod', -1, 1),
        NumberSpec('$chain/AmplifierEnvPanMod', -1, 1),
        SwitchSpec('$chain/LFOToggle'),
        IndexSpec('$chain/LFOWaveShape', 5),
        IndexSpec('$chain/LFOSync', 24),
        IndexSpec('$chain/LFOSyncToggle', 2),
        SwitchSpec('$chain/LFOGateReset'),
        NumberSpec('$chain/LFOPulseWidth', 0, 1),
        NumberSpec('$chain/LFOSpeed', 0, 1),
        NumberSpec('$chain/LFOPhase', 0, 1),
        NumberSpec('$chain/LFODelay', 0, 1),
        NumberSpec('$chain/LFOFadeIn', 0, 1),
        // The filter's envelope, then the amplifier's.
        for (final envelope in ['$chain/Envelope.0', '$chain/Envelope.1']) ...[
          SwitchSpec('$envelope/ExponentialSlope'),
          IndexSpec('$envelope/Loop', 4),
          SwitchSpec('$envelope/FreeRun'),
          SwitchSpec('$envelope/Legato'),
          NumberSpec('$envelope/AttackMod', 0, 1),
          NumberSpec('$envelope/AttackTime', 0, 1),
          NumberSpec('$envelope/DecayTime', 0, 1),
          NumberSpec('$envelope/AmpMod', 0, 1),
          NumberSpec('$envelope/SustainLevel', 0, 1),
          NumberSpec('$envelope/SustainTime', 0, 1),
          NumberSpec('$envelope/ReleaseTime', 0, 1),
        ],
        // Filter 1 into filter 2, or filter 2 following filter 1.
        if (chain == 'SignalChain1')
          NumberSpec('$chain/FilterToFilter2', 0, 1)
        else
          SwitchSpec('$chain/FilterControllee'),
      ],
    ],
  );
}
