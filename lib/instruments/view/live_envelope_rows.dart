import 'package:segno/instruments/view/device_editor_layout.dart';

// The envelope Operator and Simpler share: its four times, its levels and
// curves, and its loop.

/// The synced rates of Live's envelope loops and Operator's LFO, 0..14, in
/// bars.
const List<(int, int)> liveSyncedRates = [
  (1, 48),
  (1, 32),
  (1, 24),
  (1, 16),
  (1, 12),
  (1, 8),
  (1, 6),
  (1, 4),
  (1, 3),
  (1, 2),
  (1, 1),
  (3, 2),
  (2, 1),
  (3, 1),
  (4, 1),
];

/// [envelope]'s four times, its sustain read in [level].
List<EditorControl> liveAdsr(String envelope, EditorUnit level) => [
  for (final (column, (setting, name)) in const [
    ('AttackTime', 'attack'),
    ('DecayTime', 'decay'),
    ('SustainLevel', 'sustain'),
    ('ReleaseTime', 'release'),
  ].indexed)
    if (name == 'sustain')
      editorSlider('$envelope/$setting', name, column, level)
    else
      editorSlider(
        '$envelope/$setting',
        name,
        column,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
      ),
];

/// How much the velocity shortens or lengthens [envelope]'s times.
EditorControl liveTimesByVelocity(String envelope) => editorSlider(
  '$envelope/TimeVelScale',
  'timesByVelocity',
  4,
  EditorUnit.signedPercentPoints,
);

/// What More settings adds under [envelope]'s times, its rows named from
/// [label]: the levels it runs between in [level], its curves and its loop.
List<EditorRow> liveEnvelopeMore(
  String label,
  String envelope,
  EditorUnit level,
) => [
  EditorRow(
    '${label}Shape',
    const [],
    more: [
      editorSlider('$envelope/AttackLevel', 'startLevel', 0, level),
      editorSlider(
        '$envelope/AttackSlope',
        'attackCurve',
        1,
        EditorUnit.signedPercent,
      ),
      editorSlider('$envelope/DecayLevel', 'peakLevel', 2, level),
      editorSlider(
        '$envelope/DecaySlope',
        'decayCurve',
        3,
        EditorUnit.signedPercent,
      ),
      editorSlider('$envelope/ReleaseLevel', 'endLevel', 4, level),
    ],
  ),
  EditorRow(
    '${label}Loop',
    const [],
    more: [
      editorPicker(
        '$envelope/LoopMode',
        'loop',
        0,
        options: namedOptions(const ['off', 'loop', 'beat', 'sync', 'trigger']),
      ),
      editorSlider(
        '$envelope/LoopTime',
        'loopTime',
        1,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
        shownWhen: (name: '$envelope/LoopMode', values: const {1}),
      ),
      editorPicker(
        '$envelope/RepeatTime',
        'repeatTime',
        1,
        options: syncedRateOptions(liveSyncedRates),
        shownWhen: (name: '$envelope/LoopMode', values: const {2, 3}),
      ),
      editorSlider(
        '$envelope/ReleaseSlope',
        'releaseCurve',
        2,
        EditorUnit.signedPercent,
      ),
    ],
  ),
];
