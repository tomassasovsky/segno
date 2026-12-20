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

/// Where Sampler's LFO 2 and LFO 3 keep their settings.
const List<String> samplerAuxLfos = [
  'AuxLfos.0/Slot/Value/SimplerAuxLfo',
  'AuxLfos.1/Slot/Value/SimplerAuxLfo',
];

/// Where Sampler's oscillator keeps its settings.
const samplerOsc = 'Player/SubOsc/Slot/Value/SimplerSubOsc';

/// Where Sampler's shaper keeps its settings.
const samplerShaper = 'Shaper/Slot/Value/SimplerShaper';

/// Where Sampler's auxiliary envelope keeps its settings.
const samplerAuxEnvelope = 'AuxEnv/Slot/Value/SimplerAuxEnvelope';

/// The modulation sources whose only settings are their two connections:
/// the key, the velocity, the release velocity, and the controllers
/// (pressure, pitch bend, mod wheel, CC 4, CC 74 and the note's own pitch
/// bend).
const List<String> samplerModSources = [
  'KeyDst',
  'VelDst',
  'RelVelDst',
  'MidiCtrl.0',
  'MidiCtrl.1',
  'MidiCtrl.2',
  'MidiCtrl.3',
  'MidiCtrl.4',
  'MidiCtrl.5',
];

/// What a sample player's modulation connection drives, by the index its
/// `Connection` stores; the first drives nothing.
const List<String> samplerModTargets = [
  'off',
  'sampleSelector',
  'sampleOffset',
  'loopStart',
  'loopLength',
  'releaseLoop',
  'pitch',
  'pitchSample',
  'pitchOsc',
  'pitchEnvelopeAmount',
  'oscVolume',
  'shaperAmount',
  'filterFrequency',
  'filterQ',
  'filterResonance',
  'filterMorph',
  'filterDrive',
  'filterEnvelopeAmount',
  'volume',
  'pan',
  'time',
  'lfo1Rate',
  'lfo1Volume',
  'lfo1Pan',
  'lfo1Filter',
  'lfo1Pitch',
  'lfo2Rate',
  'lfo2AmountA',
  'lfo2AmountB',
  'lfo3Rate',
  'lfo3AmountA',
  'lfo3AmountB',
];

/// The groups a sample player's preset holds only while that part of the
/// device has been opened once: a preset without one stores no values for
/// it, and plays it as off.
const List<String> samplerSlots = [
  samplerFilter,
  samplerLfo,
  samplerPitchEnvelope,
  ...samplerAuxLfos,
  samplerOsc,
  samplerShaper,
  samplerAuxEnvelope,
];

/// Where a sample zone names the sample it plays: its place in Live's Core
/// Library (`Samples/...`).
const samplerZonePlace = 'SampleRef/FileRef/RelativePath';

/// Every setting of one sample zone a sample player plays, typed, in the
/// order Segno's device takes them: numbers, and one switch (`Link`). A
/// zone also names its sample ([samplerZonePlace]), which is text, not a
/// setting.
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
    // with a sustain loop, the zone starts at the loop's start
    const SwitchSpec('Link'),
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
      ..._lfo(samplerLfo),
      // Sampler's LFO 2 and LFO 3, each with its two connections.
      for (final (index, lfo) in samplerAuxLfos.indexed) ...[
        SwitchSpec('AuxLfos.$index/IsOn'),
        ..._lfo(lfo),
        ..._connections('$lfo/ModDst'),
      ],
      // The connections of the key, the velocities and the controllers.
      for (final source in samplerModSources) ..._connections(source),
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
      // Sampler's oscillator, which modulates the sample's reading (FM) or
      // its level (AM/RM).
      const SwitchSpec('Player/SubOsc/IsOn'),
      const IndexSpec('$samplerOsc/Mode', 2),
      const IndexSpec('$samplerOsc/Type', 21),
      const NumberSpec('$samplerOsc/Volume', 0.0003162277571, 1),
      const NumberSpec('$samplerOsc/VolumeVelScale', 0, 1),
      const SwitchSpec('$samplerOsc/IsFixedFreq'),
      const IntegerSpec('$samplerOsc/TuneCoarse', -2, 48),
      const NumberSpec('$samplerOsc/TuneFine', 0, 1000),
      const NumberSpec('$samplerOsc/FreqFixed', 10, 1000),
      const IndexSpec('$samplerOsc/FreqFixedMul', 5),
      ..._envelope('$samplerOsc/Envelope', level: 0.0003162277571),
      // Sampler's shaper.
      const SwitchSpec('Shaper/IsOn'),
      const IndexSpec('$samplerShaper/Type', 4),
      const NumberSpec('$samplerShaper/Amount', 0, 100),
      const SwitchSpec('$samplerShaper/Structure'),
      // Sampler's auxiliary envelope and its two connections.
      const SwitchSpec('AuxEnv/IsOn'),
      ..._envelope(samplerAuxEnvelope, level: 0),
      ..._connections('$samplerAuxEnvelope/ModDst'),
      // Simpler's (true): Start, Length and Loop above set the region over
      // the whole zone. Sampler's (false): each zone plays its own region
      // and loops, which its connections move.
      const SwitchSpec('Player/LoopModulators/IsModulated'),
      // the selector each zone's selector range is matched against
      const NumberSpec('Player/SampleSelector', 0, 127),
      // the curve of the zones' crossfades: linear (0) or sine (1)
      const IndexSpec('Player/MultiSampleMap/LayerCrossfade', 2),
    ],
  );

  /// An LFO's thirteen settings, under [lfo].
  static List<ParameterSpec> _lfo(String lfo) => [
    IndexSpec('$lfo/Type', 6),
    NumberSpec('$lfo/Frequency', 0.009999999776, 30),
    IndexSpec('$lfo/RateType', 2),
    IndexSpec('$lfo/BeatRate', 22),
    IndexSpec('$lfo/StereoMode', 2),
    NumberSpec('$lfo/Spin', 0, 0.5),
    NumberSpec('$lfo/Phase', 0, 360),
    NumberSpec('$lfo/Offset', 0, 360),
    NumberSpec('$lfo/FrequencyKeyScale', 0, 1),
    NumberSpec('$lfo/Smooth', 0, 1),
    NumberSpec('$lfo/Attack', 0.1000000015, 20000),
    SwitchSpec('$lfo/Retrigger'),
    NumberSpec('$lfo/Width', 0, 1),
  ];

  /// A modulation source's two connections under [source]: each an amount
  /// in percent and the target it drives ([samplerModTargets]).
  static List<ParameterSpec> _connections(String source) => [
    for (final slot in ['ModConnections.0', 'ModConnections.1']) ...[
      NumberSpec('$source/$slot/Amount', -100, 100),
      IndexSpec('$source/$slot/Connection', samplerModTargets.length),
    ],
  ];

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
