import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/live_envelope_rows.dart';
import 'package:segno/l10n/l10n.dart';

const _filter = 'Filter/Slot/Value/SimplerFilter';
const _lfo = 'Lfo/Slot/Value/SimplerLfo';
const _pitchEnv = 'Pitch/Envelope/Slot/Value/SimplerPitchEnvelope';
const _mode = 'Globals/PlaybackMode';

/// Shown in Classic mode, where the sample plays while the key is held.
const EditorShownWhen _classic = (name: _mode, values: {0});

/// Shown in One-Shot mode, where the whole sample plays from one press.
const EditorShownWhen _oneShot = (name: _mode, values: {1});

/// The voice counts `Globals/NumVoices` 0..13 stands for.
const List<int> simplerVoiceCounts = [
  1,
  2,
  3,
  4,
  5,
  6,
  7,
  8,
  10,
  12,
  14,
  16,
  20,
  24,
];

/// The synced LFO rates `BeatRate` 0..21 stands for, in bars.
const List<(int, int)> _beatRates = [
  (1, 64),
  (1, 48),
  (1, 32),
  (1, 24),
  (1, 16),
  (1, 12),
  (1, 8),
  (1, 6),
  (3, 16),
  (1, 4),
  (5, 16),
  (1, 3),
  (3, 8),
  (1, 2),
  (3, 4),
  (1, 1),
  (3, 2),
  (2, 1),
  (3, 1),
  (4, 1),
  (6, 1),
  (8, 1),
];

/// A synced LFO rate's name as Live writes it: whole bars counted, the
/// rest as the fraction of a bar.
List<String> _beatRateNames(AppLocalizations l10n) => [
  for (final (n, d) in _beatRates)
    if (d == 1)
      l10n.deviceEditorSyncBars(n)
    else if (n == 3 && d == 2)
      l10n.deviceEditorSyncBarAndHalf
    else
      '$n/$d',
];

final _sample = EditorTab('sample', [
  EditorRow('playback', [
    editorSelector(
      _mode,
      'mode',
      0,
      namedOptions(const ['classic', 'oneShot']),
      span: 2,
    ),
    editorCheck('Player/Reverse', 'reverse', 2),
  ]),
  EditorRow('region', [
    editorSlider(
      'Player/LoopModulators/SampleStart',
      'start',
      0,
      EditorUnit.percent,
    ),
    editorSlider(
      'Player/LoopModulators/SampleLength',
      'length',
      1,
      EditorUnit.percent,
    ),
  ]),
  EditorRow(
    'loop',
    [
      editorCheck('Player/LoopModulators/LoopOn', 'enabled', 0),
      editorSlider(
        'Player/LoopModulators/LoopLength',
        'loopLength',
        1,
        EditorUnit.percent,
      ),
      editorSlider(
        'Player/LoopModulators/LoopFade',
        'loopFade',
        2,
        EditorUnit.percent,
      ),
    ],
    more: [editorCheck('Player/UseConstPowCrossfade', 'equalPowerFade', 3)],
  ),
  EditorRow('oneShot', [
    editorSlider(
      'VolumeAndPan/OneShotEnvelope/FadeInTime',
      'fadeIn',
      0,
      EditorUnit.milliseconds,
      scale: EditorScale.power,
      curve: 3,
      shownWhen: _oneShot,
    ),
    editorSlider(
      'VolumeAndPan/OneShotEnvelope/FadeOutTime',
      'fadeOut',
      1,
      EditorUnit.milliseconds,
      scale: EditorScale.power,
      curve: 3,
      shownWhen: _oneShot,
    ),
    editorPicker(
      'VolumeAndPan/OneShotEnvelope/SustainMode',
      'sustainMode',
      2,
      options: namedOptions(const ['trigger', 'gate']),
      shownWhen: _oneShot,
    ),
  ]),
]);

final _volume = EditorTab('volume', [
  EditorRow(
    'output',
    [
      editorSlider('VolumeAndPan/Volume', 'volume', 0, EditorUnit.decibelValue),
      editorSlider(
        'VolumeAndPan/VolumeVelScale',
        'velocityToVolume',
        1,
        EditorUnit.percent,
      ),
    ],
    more: [
      editorSlider(
        'VolumeAndPan/VolumeKeyScale',
        'levelByKey',
        2,
        EditorUnit.signedPercent,
      ),
    ],
  ),
  EditorRow(
    'panorama',
    [
      editorSlider(
        'VolumeAndPan/Panorama',
        'pan',
        0,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
    ],
    more: [
      editorSlider(
        'VolumeAndPan/PanoramaKeyScale',
        'panByKey',
        1,
        EditorUnit.signedPercent,
      ),
      editorSlider(
        'VolumeAndPan/PanoramaRnd',
        'randomPan',
        2,
        EditorUnit.percent,
      ),
    ],
  ),
  EditorRow(
    'ampEnv',
    [
      for (final control in liveAdsr(
        'VolumeAndPan/Envelope',
        EditorUnit.decibels,
      ))
        control.shownIn(_classic),
    ],
    more: [liveTimesByVelocity('VolumeAndPan/Envelope').shownIn(_classic)],
  ),
  for (final row in liveEnvelopeMore(
    'ampEnv',
    'VolumeAndPan/Envelope',
    EditorUnit.decibels,
  ))
    EditorRow(
      row.label,
      [for (final control in row.controls) control.shownIn(_classic)],
      more: [for (final control in row.more) control.shownIn(_classic)],
    ),
]);

final _filterTab = EditorTab('filter', [
  EditorRow('filter', [
    editorCheck('Filter/IsOn', 'enabled', 0),
    editorPicker(
      '$_filter/Type',
      'type',
      1,
      options: namedOptions(const [
        'lowPass',
        'highPass',
        'bandPass',
        'notch',
        'morph',
      ]),
    ),
    editorSlider(
      '$_filter/Freq',
      'frequency',
      2,
      EditorUnit.hertz,
      scale: EditorScale.log,
    ),
    editorSlider('$_filter/Res', 'resonance', 3, EditorUnit.percent),
    editorSlider(
      '$_filter/X',
      'morph',
      4,
      EditorUnit.percent,
      shownWhen: (name: '$_filter/Type', values: const {4}),
    ),
  ]),
  EditorRow(
    'filterCharacter',
    const [],
    more: [
      editorPicker(
        '$_filter/CircuitLpHp',
        'circuit',
        0,
        options: namedOptions(const ['clean', 'osr', 'ms2', 'smp', 'prd']),
        shownWhen: (name: '$_filter/Type', values: const {0, 1}),
      ),
      editorPicker(
        '$_filter/CircuitBpNoMo',
        'circuit',
        0,
        options: namedOptions(const ['clean', 'osr']),
        shownWhen: (name: '$_filter/Type', values: const {2, 3, 4}),
      ),
      editorSelector(
        '$_filter/Slope',
        'slope',
        1,
        (_) => const ['12 dB', '24 dB'],
      ),
      editorSlider('$_filter/Drive', 'drive', 2, EditorUnit.decibelValue),
    ],
  ),
  EditorRow('filterKey', [
    editorSlider(
      '$_filter/ModByPitch',
      'frequencyByKey',
      0,
      EditorUnit.percent,
    ),
    editorSlider(
      '$_filter/ModByVelocity',
      'frequencyByVelocity',
      1,
      EditorUnit.percent,
    ),
    editorSlider(
      '$_filter/ModByLfo',
      'lfoToFrequency',
      2,
      EditorUnit.fineSemitones,
    ),
  ]),
  EditorRow(
    'filterEnv',
    [
      editorCheck('$_filter/Envelope/IsOn', 'enabled', 0),
      editorSlider(
        '$_filter/Envelope/Amount',
        'envelopeAmount',
        1,
        EditorUnit.fineSemitones,
        fromMiddle: true,
      ),
    ],
    more: [liveTimesByVelocity('$_filter/Envelope')],
  ),
  EditorRow(
    'filterEnvTimes',
    liveAdsr('$_filter/Envelope', EditorUnit.percent),
  ),
  ...liveEnvelopeMore('envelope', '$_filter/Envelope', EditorUnit.percent),
]);

final _pitch = EditorTab('pitch', [
  EditorRow('pitch', [
    editorStepper('Pitch/TransposeKey', 'transpose', 0, EditorUnit.semitones),
    editorSlider('Pitch/TransposeFine', 'detune', 1, EditorUnit.cents),
    editorSlider('Pitch/PitchLfoAmount', 'lfoToPitch', 2, EditorUnit.percent),
  ]),
  EditorRow(
    'pitchEnv',
    [
      editorCheck('Pitch/Envelope/IsOn', 'enabled', 0),
      editorSlider(
        '$_pitchEnv/Amount',
        'envelopeAmount',
        1,
        EditorUnit.fineSemitones,
        fromMiddle: true,
      ),
    ],
    more: [liveTimesByVelocity(_pitchEnv)],
  ),
  EditorRow('pitchEnvTimes', liveAdsr(_pitchEnv, EditorUnit.signedPercent)),
  ...liveEnvelopeMore('pitchEnv', _pitchEnv, EditorUnit.signedPercent),
]);

final _lfoTab = EditorTab('lfo', [
  EditorRow(
    'lfo',
    [
      editorCheck('Lfo/IsOn', 'enabled', 0),
      editorPicker(
        '$_lfo/Type',
        'wave',
        1,
        options: namedOptions(const [
          'sine',
          'square',
          'triangle',
          'sawUp',
          'sawDown',
          'random',
        ]),
      ),
      editorSelector(
        '$_lfo/RateType',
        'rateMode',
        2,
        namedOptions(const ['free', 'sync']),
      ),
      editorSlider(
        '$_lfo/Frequency',
        'rate',
        3,
        EditorUnit.hertz,
        scale: EditorScale.log,
        shownWhen: (name: '$_lfo/RateType', values: const {0}),
      ),
      editorPicker(
        '$_lfo/BeatRate',
        'syncedRate',
        3,
        options: _beatRateNames,
        shownWhen: (name: '$_lfo/RateType', values: const {1}),
      ),
    ],
    more: [
      editorSlider(
        '$_lfo/FrequencyKeyScale',
        'rateByKey',
        4,
        EditorUnit.percent,
      ),
    ],
  ),
  EditorRow(
    'lfoStart',
    [
      editorCheck('$_lfo/Retrigger', 'retrigger', 0),
      editorSlider('$_lfo/Offset', 'startPhase', 1, EditorUnit.degrees),
      editorSlider(
        '$_lfo/Attack',
        'fadeIn',
        2,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
      ),
    ],
    more: [editorSlider('$_lfo/Smooth', 'smooth', 3, EditorUnit.percent)],
  ),
  EditorRow(
    'lfoStereo',
    const [],
    more: [
      editorSelector(
        '$_lfo/StereoMode',
        'stereoMode',
        0,
        namedOptions(const ['phase', 'spin']),
      ),
      editorSlider(
        '$_lfo/Phase',
        'stereoPhase',
        1,
        EditorUnit.degrees,
        shownWhen: (name: '$_lfo/StereoMode', values: const {0}),
      ),
      editorSlider(
        '$_lfo/Spin',
        'spin',
        1,
        EditorUnit.percent,
        shownWhen: (name: '$_lfo/StereoMode', values: const {1}),
      ),
      editorSlider(
        '$_lfo/Width',
        'width',
        2,
        EditorUnit.percent,
        shownWhen: (name: '$_lfo/Type', values: const {5}),
      ),
    ],
  ),
  EditorRow('lfoTargets', [
    editorSlider(
      'VolumeAndPan/VolumeLfoAmount',
      'lfoToLevel',
      0,
      EditorUnit.percent,
    ),
    editorSlider(
      'VolumeAndPan/PanoramaLfoAmount',
      'lfoToPan',
      1,
      EditorUnit.percent,
    ),
  ]),
]);

final _voice = EditorTab('voice', [
  EditorRow('voices', [
    editorPicker(
      'Globals/NumVoices',
      'voiceCount',
      0,
      options: (_) => [for (final count in simplerVoiceCounts) '$count'],
    ),
    editorCheck('Globals/RetriggerMode', 'retrigger', 1),
    editorSlider('Globals/SpreadAmount', 'spread', 2, EditorUnit.percentPoints),
    editorStepper(
      'Globals/PitchBendRange',
      'pitchBendRange',
      3,
      EditorUnit.semitones,
    ),
  ]),
  EditorRow('glide', [
    editorPicker(
      'Globals/PortamentoMode',
      'mode',
      0,
      options: namedOptions(const ['off', 'glide', 'portamento']),
    ),
    editorSlider(
      'Globals/PortamentoTime',
      'glideTime',
      1,
      EditorUnit.milliseconds,
      scale: EditorScale.log,
      shownWhen: (name: 'Globals/PortamentoMode', values: const {1, 2}),
    ),
  ]),
  EditorRow(
    'envTimes',
    [
      editorSlider(
        'Globals/EnvScale/EnvTime',
        'times',
        0,
        EditorUnit.signedPercentPoints,
        fromMiddle: true,
      ),
      editorSlider(
        'Globals/EnvScale/EnvTimeKeyScale',
        'timesByKey',
        1,
        EditorUnit.signedPercentPoints,
        fromMiddle: true,
      ),
    ],
    more: [
      editorStepper(
        'Globals/KeyZoneShift',
        'zoneShift',
        3,
        EditorUnit.semitones,
      ),
    ],
  ),
]);

/// Where each modulation source keeps its two connections, by the row
/// that names it.
const Map<String, String> _modSources = {
  'lfo2': 'AuxLfos.0/Slot/Value/SimplerAuxLfo/ModDst',
  'lfo3': 'AuxLfos.1/Slot/Value/SimplerAuxLfo/ModDst',
  'auxEnv': 'AuxEnv/Slot/Value/SimplerAuxEnvelope/ModDst',
  'key': 'KeyDst',
  'velocity': 'VelDst',
  'releaseVelocity': 'RelVelDst',
  'pressure': 'MidiCtrl.0',
  'pitchBend': 'MidiCtrl.1',
  'modWheel': 'MidiCtrl.2',
  'cc4': 'MidiCtrl.3',
  'cc74': 'MidiCtrl.4',
  'noteBend': 'MidiCtrl.5',
};

/// What a connection drives, by the index it stores.
const List<String> _modTargets = [
  'off',
  'sampleSelector',
  'sampleOffset',
  'loopStart',
  'loopLength',
  'releaseLoop',
  'pitch',
  'pitchSample',
  'pitchOsc',
  'pitchEnvelope',
  'oscVolume',
  'shaperAmount',
  'filterFrequency',
  'filterQ',
  'filterResonance',
  'filterMorph',
  'filterDrive',
  'filterEnvelope',
  'volume',
  'pan',
  'times',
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

/// [source]'s two connections: each the target it drives, then by how
/// much.
List<EditorRow> _connectionRows(String source) => [
  EditorRow(source, [
    for (var i = 0; i < 2; i++) ...[
      editorPicker(
        '${_modSources[source]}/ModConnections.$i/Connection',
        'target${i + 1}',
        i * 2,
        options: namedOptions(_modTargets),
      ),
      editorSlider(
        '${_modSources[source]}/ModConnections.$i/Amount',
        'amount${i + 1}',
        i * 2 + 1,
        EditorUnit.signedPercentPoints,
        fromMiddle: true,
      ),
    ],
  ]),
];

/// Simpler's editor. The sample comes with the preset and is not chosen
/// here. Snap (the markers moved to the sample's transients), the reading
/// quality, the rate the modulation is worked out at and whether the
/// envelope time scale moves the attack are kept as stored and not shown:
/// this build plays them one way.
final DeviceEditorLayout simplerEditorLayout = DeviceEditorLayout([
  _sample,
  _volume,
  _filterTab,
  _pitch,
  _lfoTab,
  _voice,
]);

/// Sampler's editor: Simpler's, and the modulation connections of Sampler's
/// sources.
final DeviceEditorLayout samplerEditorLayout = DeviceEditorLayout([
  ...simplerEditorLayout.tabs,
  EditorTab.modulation(
    EditorMatrix(
      sources: _modSources.keys.toList(),
      // They move only for what this build does not read: the release
      // velocity, CC 4, CC 74 and the note's own pitch bend.
      unoffered: const {'releaseVelocity', 'cc4', 'cc74', 'noteBend'},
      rowsOf: (_, source) => _connectionRows(source),
    ),
  ),
]);
