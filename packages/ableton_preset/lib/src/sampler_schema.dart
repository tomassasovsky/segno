import 'package:ableton_preset/src/device_schema.dart';

/// The two devices that store their presets in the sample player's form:
/// Simpler (`OriginalSimpler`) and Sampler (`MultiSampler`).
const samplerDevices = ['OriginalSimpler', 'MultiSampler'];

/// Where the filter's parameters sit in a sample player's preset.
const samplerFilter = 'Filter/Slot/Value/SimplerFilter';

/// Where the LFO's parameters sit in a sample player's preset.
const samplerLfo = 'Lfo/Slot/Value/SimplerLfo';

/// Where the pitch envelope's parameters sit in a sample player's preset.
const samplerPitchEnvelope = 'Pitch/Envelope/Slot/Value/SimplerPitchEnvelope';

/// The groups a sample player's preset holds only while that part of the
/// device has been opened once: a preset without one stores no values for
/// it, and plays it as off.
const List<String> samplerSlots = [
  samplerFilter,
  samplerLfo,
  samplerPitchEnvelope,
];

/// Where a sample zone names the sample it plays: its place in Live's Core
/// Library (`Samples/...`).
const samplerZonePlace = 'SampleRef/FileRef/RelativePath';

/// Every setting of one sample zone a sample player plays, typed, in the
/// order Segno's device takes them. A zone also names its sample
/// ([samplerZonePlace]), which is text, not a setting.
final List<ParameterSpec> samplerZoneParameters = List.unmodifiable(
  <ParameterSpec>[
    for (final range in ['KeyRange', 'VelocityRange', 'SelectorRange']) ...[
      IntegerSpec('$range/Min', 0, 127),
      IntegerSpec('$range/Max', 0, 127),
      IntegerSpec('$range/CrossfadeMin', 0, 127),
      IntegerSpec('$range/CrossfadeMax', 0, 127),
    ],
    const IntegerSpec('RootKey', 0, 127),
    const NumberSpec('Detune', -50, 50),
    const NumberSpec('TuneScale', 0, 100),
    const NumberSpec('Panorama', -1, 1),
    // a linear gain up to +24 dB, the most a sample's volume takes
    const NumberSpec('Volume', 0, 15.848932),
    const IntegerSpec('SampleStart', 0, 0x7fffffff),
    const IntegerSpec('SampleEnd', 0, 0x7fffffff),
    for (final loop in ['SustainLoop', 'ReleaseLoop']) ...[
      IntegerSpec('$loop/Start', 0, 0x7fffffff),
      IntegerSpec('$loop/End', 0, 0x7fffffff),
      IndexSpec('$loop/Mode', 4),
      IntegerSpec('$loop/Crossfade', 0, 0x7fffffff),
      NumberSpec('$loop/Detune', -50, 50),
    ],
  ],
);

/// Every parameter Segno's sample player plays, typed: the sample's
/// playback, pitch, filter, amplitude, LFO and the device's own settings.
/// Times are stored in milliseconds, levels as linear gains, frequencies in
/// Hz and choices by index. The sample zones are [samplerZoneParameters],
/// read apart (`AbletonPreset.sampleParts`).
///
/// The parameters are in the order Segno's device takes them, each over the
/// range it keeps. The groups in [samplerSlots] are absent from a preset
/// that never opened them.
final class SamplerSchema extends DeviceSchema {
  /// The schema of [device], one of [samplerDevices].
  new(String device) : super(device: device, parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      // The sample's playback.
      const NumberSpec('Player/LoopModulators/SampleStart', 0, 1),
      const NumberSpec('Player/LoopModulators/SampleLength', 0, 1),
      const SwitchSpec('Player/LoopModulators/LoopOn'),
      const NumberSpec('Player/LoopModulators/LoopLength', 0, 1),
      const NumberSpec('Player/LoopModulators/LoopFade', 0, 1),
      const SwitchSpec('Player/Reverse'),
      const SwitchSpec('Player/Snap'),
      const IndexSpec('Player/InterpolationMode', 4),
      const SwitchSpec('Player/UseConstPowCrossfade'),
      // Pitch.
      const NumberSpec('Pitch/TransposeKey', -48, 48),
      const NumberSpec('Pitch/TransposeFine', -50, 50),
      const NumberSpec('Pitch/PitchLfoAmount', 0, 1),
      const SwitchSpec('Pitch/Envelope/IsOn'),
      ..._envelope(samplerPitchEnvelope, level: -1),
      const NumberSpec('$samplerPitchEnvelope/Amount', -48, 48),
      // The filter.
      const SwitchSpec('Filter/IsOn'),
      const IndexSpec('$samplerFilter/Type', 5),
      const IndexSpec('$samplerFilter/CircuitLpHp', 5),
      const IndexSpec('$samplerFilter/CircuitBpNoMo', 2),
      const SwitchSpec('$samplerFilter/Slope'),
      const NumberSpec('$samplerFilter/Freq', 30, 22000),
      const NumberSpec('$samplerFilter/Res', 0, 1.25),
      const NumberSpec('$samplerFilter/X', 0, 1),
      const NumberSpec('$samplerFilter/Drive', 0, 24),
      const SwitchSpec('$samplerFilter/Envelope/IsOn'),
      ..._envelope('$samplerFilter/Envelope', level: 0),
      const NumberSpec('$samplerFilter/Envelope/Amount', -72, 72),
      const NumberSpec('$samplerFilter/ModByPitch', 0, 1),
      const NumberSpec('$samplerFilter/ModByVelocity', 0, 1),
      const NumberSpec('$samplerFilter/ModByLfo', 0, 24),
      // the type in the older filters' numbering, which the newer filters
      // keep for their level
      const IndexSpec('$samplerFilter/LegacyType', 7),
      // Volume and pan.
      const NumberSpec('VolumeAndPan/Volume', -36, 36),
      const NumberSpec('VolumeAndPan/VolumeVelScale', 0, 1),
      const NumberSpec('VolumeAndPan/VolumeKeyScale', -1, 1),
      const NumberSpec('VolumeAndPan/VolumeLfoAmount', 0, 1),
      const NumberSpec('VolumeAndPan/Panorama', -1, 1),
      const NumberSpec('VolumeAndPan/PanoramaKeyScale', -1, 1),
      const NumberSpec('VolumeAndPan/PanoramaRnd', 0, 1),
      const NumberSpec('VolumeAndPan/PanoramaLfoAmount', 0, 1),
      ..._envelope('VolumeAndPan/Envelope', level: 0.0003162277571),
      const NumberSpec('VolumeAndPan/OneShotEnvelope/FadeInTime', 0, 2000),
      const IndexSpec('VolumeAndPan/OneShotEnvelope/SustainMode', 2),
      const NumberSpec('VolumeAndPan/OneShotEnvelope/FadeOutTime', 0, 2000),
      // The LFO.
      const SwitchSpec('Lfo/IsOn'),
      const IndexSpec('$samplerLfo/Type', 6),
      const NumberSpec('$samplerLfo/Frequency', 0.009999999776, 30),
      const IndexSpec('$samplerLfo/RateType', 2),
      const IndexSpec('$samplerLfo/BeatRate', 22),
      const IndexSpec('$samplerLfo/StereoMode', 2),
      const NumberSpec('$samplerLfo/Spin', 0, 0.5),
      const NumberSpec('$samplerLfo/Phase', 0, 360),
      const NumberSpec('$samplerLfo/Offset', 0, 360),
      const NumberSpec('$samplerLfo/FrequencyKeyScale', 0, 1),
      const NumberSpec('$samplerLfo/Smooth', 0, 1),
      const NumberSpec('$samplerLfo/Attack', 0.1000000015, 20000),
      const SwitchSpec('$samplerLfo/Retrigger'),
      const NumberSpec('$samplerLfo/Width', 0, 1),
      // The device's own settings.
      const IntegerSpec('Globals/NumVoices', 0, 13),
      const SwitchSpec('Globals/RetriggerMode'),
      const IndexSpec('Globals/ModulationResolution', 8),
      const NumberSpec('Globals/SpreadAmount', 0, 100),
      const NumberSpec('Globals/KeyZoneShift', -48, 48),
      const IndexSpec('Globals/PortamentoMode', 3),
      const NumberSpec('Globals/PortamentoTime', 0.1000000015, 10000),
      const IntegerSpec('Globals/PitchBendRange', 0, 48),
      const NumberSpec('Globals/EnvScale/EnvTime', -100, 100),
      const NumberSpec('Globals/EnvScale/EnvTimeKeyScale', -100, 100),
      const SwitchSpec('Globals/EnvScale/EnvTimeIncludeAttack'),
      // Classic and One-Shot; Slicing (2) does not play yet, so a preset
      // that slices is not read.
      const IndexSpec('Globals/PlaybackMode', 2),
    ],
  );

  /// An envelope's fourteen settings; its levels' floor is [level].
  static List<ParameterSpec> _envelope(String env, {required double level}) => [
    NumberSpec('$env/AttackTime', 0.1000000015, 20000),
    NumberSpec('$env/AttackLevel', level, 1),
    NumberSpec('$env/AttackSlope', -1, 1),
    NumberSpec('$env/DecayTime', 1, 60000),
    NumberSpec('$env/DecayLevel', level, 1),
    NumberSpec('$env/DecaySlope', -1, 1),
    NumberSpec('$env/SustainLevel', level, 1),
    NumberSpec('$env/ReleaseTime', 1, 60000),
    NumberSpec('$env/ReleaseLevel', level, 1),
    NumberSpec('$env/ReleaseSlope', -1, 1),
    IndexSpec('$env/LoopMode', 5),
    NumberSpec('$env/LoopTime', 0.200000003, 20000),
    IndexSpec('$env/RepeatTime', 15),
    NumberSpec('$env/TimeVelScale', -100, 100),
  ];
}
