import 'dart:async';
import 'dart:math' as math;

import 'package:edit_repository/edit_repository.dart';

import '../edit/scripted_edits.dart';

/// Ten seconds at the rate of the takes of `scripted_takes.dart`.
const int _round = 480000;

/// The loops of the drawing, with an x for each time round they sound in.
const Map<String, String> _loops = {
  'Drums': '.xxxxxxxx.xx.',
  'Bass': '.xxxxxxxx.xx.',
  'Guitar': 'xxxxxxxxx.xxx',
  'Keys': '...xx..xxxxxx',
  'Shaker': '.....xxxx.xx.',
  'Claps': '.......xx.xx.',
};

/// What was played live, by the id of its input.
const Map<int, String> _inputs = {0: 'Voice', 3: 'Lead'};

/// What the files of the drawn take say, 130 seconds long.
EditTake drawnFiles() => EditTake(
  source: const EditSource(takeId: 'a', folder: '/takes/a'),
  mix: const ['master-1.wav', 'master-2.wav'],
  tracks: {
    for (final (channel, _) in _loops.values.indexed)
      channel: (
        heard: null,
        lanes: [
          EditLane(files: ['stems/wet/track$channel-lane0.wav']),
        ],
      ),
  },
  inputs: {
    for (final input in _inputs.keys) input: ['input-$input.wav'],
  },
  timeline: TakeTimeline(
    sampleRate: 48000,
    frames: 13 * _round,
    logVersion: 29,
    noLoops: null,
    loops: [
      for (var loop = 0; loop < 13; loop++)
        TakeLoop(
          start: loop * _round,
          length: _round,
          fullLength: _round,
          num: 4,
          den: 4,
          bpm: 96,
          bars: 4,
        ),
    ],
    tracks: [
      for (final (channel, MapEntry(key: name, value: row))
          in _loops.entries.indexed)
        TakeTrack(
          channel: channel,
          name: name,
          lanes: const [TakeLane(lane: 0, pan: 0)],
          playing: _framesOf(row),
          sounding: _framesOf(row),
        ),
    ],
    inputs: [
      for (final MapEntry(key: input, value: name) in _inputs.entries)
        TakeInput(input: input, name: name),
    ],
  ),
);

List<FrameRange> _framesOf(String row) => [
  for (var loop = 0; loop < row.length; loop++)
    if (row[loop] == 'x') (from: loop * _round, to: (loop + 1) * _round),
];

/// The picture of a track of [drawnFiles]: a hit on each beat of its loops.
EditPicture drawnPicture(int track, {required bool dry}) {
  final row = _loops.values.elementAtOrNull(track) ?? '...xx..xxxxx.';
  return EditPicture(
    framesPerPeak: 480,
    peaks: [
      for (var peak = 0; peak < 13000; peak++)
        if (row[peak ~/ 1000] == 'x')
          (150 *
                  (.4 + .6 * math.sin(track + peak * .0129898).abs()) *
                  math.exp(-(peak % 62) / 40))
              .round()
        else
          0,
    ],
  );
}

/// Edits that write files as far as a test lets them.
class WritingEdits extends ScriptedEdits {
  new({super.take, super.pictureOf});

  /// What is written now, and what was before.
  StreamController<Mixdown>? writing;
  final List<({TakeEdit edit, String to, String name, MixdownKind kind})>
  written = [];

  /// Whether what was written was given up.
  bool isLeft = false;

  @override
  Future<bool> hasEdit(String takeId) async => edit != null;

  @override
  Stream<Mixdown> render(
    TakeEdit edit, {
    required String to,
    required String name,
    required MixdownKind kind,
    bool replace = false,
  }) {
    written.add((edit: edit, to: to, name: name, kind: kind));
    return (writing = StreamController(onCancel: () => isLeft = true)).stream;
  }
}
