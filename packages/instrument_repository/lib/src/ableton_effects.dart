import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:segno_engine/segno_engine.dart'
    show InstrumentEffect, InstrumentEffectValues, kInstrumentEffectsMax;

/// The element name of a chain's mixer, which plays as the chain's last
/// effect: its volume and pan.
const abletonChainMixer = 'AudioBranchMixerDevice';

/// A Live effect this build plays after an instrument: the engine's effect,
/// and its parameters by preset name in the engine's order.
final class AbletonEffectTable {
  /// An effect table.
  const new({required this.engine, required this.parameters});

  /// The engine's effect.
  final InstrumentEffect engine;

  /// Every parameter the engine takes, by its name in the preset, in the
  /// engine's order: On first. The engine keeps each in its range.
  final List<String> parameters;

  /// The [device] effect storing [stored], or null when it does not store
  /// every parameter as a finite number.
  AbletonEffect? effectOf(String device, Map<String, StoredValue> stored) {
    final values = <String, double>{};
    for (final name in parameters) {
      final value = switch (stored[name]?.raw) {
        'true' => 1.0,
        'false' => 0.0,
        final raw => double.tryParse(raw ?? ''),
      };
      if (value == null || !value.isFinite) return null;
      values[name] = value;
    }
    return AbletonEffect(device: device, values: Map.unmodifiable(values));
  }
}

/// The effects this build plays from presets, by their element name.
const Map<String, AbletonEffectTable> abletonEffects = {
  abletonChainMixer: AbletonEffectTable(
    engine: InstrumentEffect.mixer,
    parameters: ['On', 'Volume', 'Panorama'],
  ),
  'Saturator': AbletonEffectTable(
    engine: InstrumentEffect.saturator,
    parameters: [
      'On',
      'PreDrive',
      'PreDcFilter',
      'Type',
      'ColorOn',
      'BaseDrive',
      'ColorFrequency',
      'ColorWidth',
      'ColorDepth',
      'PostClip',
      'PostDrive',
      'DryWet',
      'BassShaperThreshold',
      'WsDrive',
      'WsLin',
      'WsCurve',
      'WsDamp',
      'WsPeriod',
      'WsDepth',
      'Oversampling',
    ],
  ),
  'Delay': AbletonEffectTable(
    engine: InstrumentEffect.delay,
    parameters: [
      'On',
      'DelayLine_SmoothingMode',
      'DelayLine_Link',
      'DelayLine_PingPong',
      'DelayLine_SyncL',
      'DelayLine_SyncR',
      'DelayLine_TimeL',
      'DelayLine_TimeR',
      'DelayLine_SimpleDelayTimeL',
      'DelayLine_SimpleDelayTimeR',
      'DelayLine_PingPongDelayTimeL',
      'DelayLine_PingPongDelayTimeR',
      'DelayLine_SyncedSixteenthL',
      'DelayLine_SyncedSixteenthR',
      'DelayLine_OffsetL',
      'DelayLine_OffsetR',
      'DelayLine_CompatibilityMode',
      'Feedback',
      'Freeze',
      'Filter_On',
      'Filter_Frequency',
      'Filter_Bandwidth',
      'Modulation_Frequency',
      'Modulation_AmountTime',
      'Modulation_AmountFilter',
      'DryWet',
      'DryWetMode',
      'EcoProcessing',
    ],
  ),
  'Reverb': AbletonEffectTable(
    engine: InstrumentEffect.reverb,
    parameters: [
      'On',
      'PreDelay',
      'BandHighOn',
      'BandLowOn',
      'BandFreq',
      'BandWidth',
      'SpinOn',
      'EarlyReflectModFreq',
      'EarlyReflectModDepth',
      'DiffuseDelay',
      'ShelfHighOn',
      'HighFilterType',
      'ShelfHiFreq',
      'ShelfHiGain',
      'ShelfLowOn',
      'ShelfLoFreq',
      'ShelfLoGain',
      'ChorusOn',
      'SizeModFreq',
      'SizeModDepth',
      'DecayTime',
      'AllPassGain',
      'AllPassSize',
      'FreezeOn',
      'FlatOn',
      'CutOn',
      'RoomSize',
      'SizeSmoothing',
      'StereoSeparation',
      'RoomType',
      'MixReflect',
      'MixDiffuse',
      'MixDirect',
    ],
  ),
  'ChannelEq': AbletonEffectTable(
    engine: InstrumentEffect.channelEq,
    parameters: [
      'On',
      'HighpassOn',
      'LowShelfGain',
      'MidGain',
      'MidFrequency',
      'HighShelfGain',
      'Gain',
    ],
  ),
  'Chorus2': AbletonEffectTable(
    engine: InstrumentEffect.chorus,
    parameters: [
      'On',
      'Mode',
      'Shaping',
      'Rate',
      'Amount',
      'Feedback',
      'InvertFeedback',
      'VibratoOffset',
      'HighpassEnabled',
      'HighpassFrequency',
      'Width',
      'Warmth',
      'OutputGain',
      'DryWet',
    ],
  ),
  'PhaserNew': AbletonEffectTable(
    engine: InstrumentEffect.phaser,
    parameters: [
      'On',
      'Modulation_Amount',
      'Modulation_Waveform',
      'Modulation_Frequency',
      'Modulation_Frequency2',
      'Modulation_Sync',
      'Modulation_Sync2',
      'Modulation_SyncedRate',
      'Modulation_SyncedRate2',
      'Modulation_PhaseOffset',
      'Modulation_SpinEnabled',
      'Modulation_Spin',
      'Modulation_DutyCycle',
      'Modulation_LfoBlend',
      'Modulation_EnvelopeEnabled',
      'Modulation_EnvelopeAmount',
      'Modulation_EnvelopeAttack',
      'Modulation_EnvelopeRelease',
      'Mode',
      'Notches',
      'FlangerDelayTime',
      'DoublerDelayTime',
      'ModulationBlend',
      'CenterFrequency',
      'Spread',
      'Feedback',
      'Warmth',
      'SafeBassFrequency',
      'InvertWet',
      'OutputGain',
      'DryWet',
    ],
  ),
  'Limiter': AbletonEffectTable(
    engine: InstrumentEffect.limiter,
    parameters: [
      'On',
      'Gain',
      'Ceiling',
      'Release',
      'AutoRelease',
      'LinkAmount',
      'LinkAmountMidSide',
      'Lookahead',
      'Routing',
      'Mode',
      'Maximize',
      'MaximizeThreshold',
      'MaximizeOutput',
      'LegacySmoothing',
    ],
  ),
  'Eq8': AbletonEffectTable(
    engine: InstrumentEffect.eqEight,
    parameters: [
      'On',
      'Precision',
      'Mode',
      'GlobalGain',
      'Scale',
      'AdaptiveQ',
      'AdaptiveQFactor',
      'AdaptiveQAffectsShelves',
      'Live8ShelfScaleLegacyMode',
      'Bands.0/ParameterA/IsOn',
      'Bands.0/ParameterA/Mode',
      'Bands.0/ParameterA/Freq',
      'Bands.0/ParameterA/Gain',
      'Bands.0/ParameterA/Q',
      'Bands.0/ParameterB/IsOn',
      'Bands.0/ParameterB/Mode',
      'Bands.0/ParameterB/Freq',
      'Bands.0/ParameterB/Gain',
      'Bands.0/ParameterB/Q',
      'Bands.1/ParameterA/IsOn',
      'Bands.1/ParameterA/Mode',
      'Bands.1/ParameterA/Freq',
      'Bands.1/ParameterA/Gain',
      'Bands.1/ParameterA/Q',
      'Bands.1/ParameterB/IsOn',
      'Bands.1/ParameterB/Mode',
      'Bands.1/ParameterB/Freq',
      'Bands.1/ParameterB/Gain',
      'Bands.1/ParameterB/Q',
      'Bands.2/ParameterA/IsOn',
      'Bands.2/ParameterA/Mode',
      'Bands.2/ParameterA/Freq',
      'Bands.2/ParameterA/Gain',
      'Bands.2/ParameterA/Q',
      'Bands.2/ParameterB/IsOn',
      'Bands.2/ParameterB/Mode',
      'Bands.2/ParameterB/Freq',
      'Bands.2/ParameterB/Gain',
      'Bands.2/ParameterB/Q',
      'Bands.3/ParameterA/IsOn',
      'Bands.3/ParameterA/Mode',
      'Bands.3/ParameterA/Freq',
      'Bands.3/ParameterA/Gain',
      'Bands.3/ParameterA/Q',
      'Bands.3/ParameterB/IsOn',
      'Bands.3/ParameterB/Mode',
      'Bands.3/ParameterB/Freq',
      'Bands.3/ParameterB/Gain',
      'Bands.3/ParameterB/Q',
      'Bands.4/ParameterA/IsOn',
      'Bands.4/ParameterA/Mode',
      'Bands.4/ParameterA/Freq',
      'Bands.4/ParameterA/Gain',
      'Bands.4/ParameterA/Q',
      'Bands.4/ParameterB/IsOn',
      'Bands.4/ParameterB/Mode',
      'Bands.4/ParameterB/Freq',
      'Bands.4/ParameterB/Gain',
      'Bands.4/ParameterB/Q',
      'Bands.5/ParameterA/IsOn',
      'Bands.5/ParameterA/Mode',
      'Bands.5/ParameterA/Freq',
      'Bands.5/ParameterA/Gain',
      'Bands.5/ParameterA/Q',
      'Bands.5/ParameterB/IsOn',
      'Bands.5/ParameterB/Mode',
      'Bands.5/ParameterB/Freq',
      'Bands.5/ParameterB/Gain',
      'Bands.5/ParameterB/Q',
      'Bands.6/ParameterA/IsOn',
      'Bands.6/ParameterA/Mode',
      'Bands.6/ParameterA/Freq',
      'Bands.6/ParameterA/Gain',
      'Bands.6/ParameterA/Q',
      'Bands.6/ParameterB/IsOn',
      'Bands.6/ParameterB/Mode',
      'Bands.6/ParameterB/Freq',
      'Bands.6/ParameterB/Gain',
      'Bands.6/ParameterB/Q',
      'Bands.7/ParameterA/IsOn',
      'Bands.7/ParameterA/Mode',
      'Bands.7/ParameterA/Freq',
      'Bands.7/ParameterA/Gain',
      'Bands.7/ParameterA/Q',
      'Bands.7/ParameterB/IsOn',
      'Bands.7/ParameterB/Mode',
      'Bands.7/ParameterB/Freq',
      'Bands.7/ParameterB/Gain',
      'Bands.7/ParameterB/Q',
    ],
  ),
  'StereoGain': AbletonEffectTable(
    engine: InstrumentEffect.utility,
    parameters: [
      'On',
      'PhaseInvertL',
      'PhaseInvertR',
      'ChannelMode',
      'StereoWidth',
      'MidSideBalance',
      'MidSideBalanceOn',
      'Mono',
      'BassMono',
      'BassMonoFrequency',
      'BassMonoAudition',
      'Balance',
      'Gain',
      'LegacyGain',
      'Mute',
      'DcFilter',
      'LegacyMode',
    ],
  ),
  'Compressor2': AbletonEffectTable(
    engine: InstrumentEffect.compressor,
    parameters: [
      'On',
      'Threshold',
      'Ratio',
      'ExpansionRatio',
      'Attack',
      'Release',
      'AutoReleaseControlOnOff',
      'Gain',
      'GainCompensation',
      'DryWet',
      'Model',
      'LegacyModel',
      'LogEnvelope',
      'Knee',
      'LookAhead',
      'SideListen',
      'SideChainEq_On',
      'SideChainEq_Mode',
      'SideChainEq_Freq',
      'SideChainEq_Q',
      'SideChainEq_Gain',
      'RmsTimeShort',
      'RmsTimeLong',
      'ReleaseTimeShort',
      'ReleaseTimeLong',
      'CrossfaderSmoothingTime',
    ],
  ),
  'DrumBuss': AbletonEffectTable(
    engine: InstrumentEffect.drumBuss,
    parameters: [
      'On',
      'EnableCompression',
      'DriveAmount',
      'DriveType',
      'CrunchAmount',
      'DampingFrequency',
      'TransientShaping',
      'BoomFrequency',
      'BoomAmount',
      'BoomDecay',
      'BoomAudition',
      'InputTrim',
      'OutputGain',
      'DryWet',
    ],
  ),
};

/// [effects] as the engine takes them, or null when they are more than a
/// slot holds ([kInstrumentEffectsMax]), or one is not exactly an effect
/// this build plays.
List<InstrumentEffectValues>? engineEffects(List<AbletonEffect> effects) {
  if (effects.length > kInstrumentEffectsMax) return null;
  final out = <InstrumentEffectValues>[];
  for (final effect in effects) {
    final table = abletonEffects[effect.device];
    if (table == null || effect.values.length != table.parameters.length) {
      return null;
    }
    final values = <double>[];
    for (final name in table.parameters) {
      final value = effect.values[name];
      if (value == null || !value.isFinite) return null;
      values.add(value);
    }
    out.add(InstrumentEffectValues(table.engine, values));
  }
  return out;
}
