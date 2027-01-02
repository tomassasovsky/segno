import 'dart:math' as math;

import 'package:edit_repository/edit_repository.dart';
import 'package:takes_repository/takes_repository.dart';

const drawnSource = EditSource(takeId: 'take-1', folder: '/takes/take-1');

/// Its frames in a second.
const rate = 2000;

/// The frames of a time round: four bars of four beats at 96 BPM.
const int round = rate * 10;

/// The take as it is on this device.
LocalTake drawnTake({
  TakeFiles files = TakeFiles.everyTrack,
  Set<int> dry = const {},
  TakeStretch? trim,
  TakeBalance balance = const TakeBalance(),
}) => LocalTake(
  id: 'take-1',
  folder: TakeFolder(
    path: '/takes/take-1',
    files: files,
    name: 'Paper Lanterns',
    at: DateTime.utc(2026, 12, 20),
    sampleRate: rate,
    frames: 13 * round,
    dry: dry,
  ),
  trim: trim,
  balance: balance,
);

/// The tracks of the drawing, with an x for each time round they sound in and
/// an m where they were muted. The last two were played live, and the console
/// can make only the voice again.
const Map<String, String> _drawn = {
  'Drums': '.xxxxxxxx.xx.',
  'Bass': '.xxxxxxxx.xx.',
  'Guitar': 'xxxxxxxxx.xxx',
  'Keys': '...xxmmxxxxxx',
  'Shaker': '.....xxxx.xx.',
  'Claps': '.......xx.xx.',
  'Voice': '...xx..xxxxx.',
  'Lead': '..........xx.',
};

const _parts = [
  ('Intro', 1),
  ('Verse', 2),
  ('Chorus', 2),
  ('Verse', 2),
  ('Chorus', 2),
  ('Bridge', 1),
  ('Chorus', 2),
  ('Outro', 1),
];

const _looped = 6;

/// The indexes of some tracks of [drawnEdit].
const drums = 0;
const bass = 1;
const guitar = 2;
const keys = 3;
const voice = 6;
const lead = 7;

/// The take of the drawing, 2:10 long. With [named] false its parts have
/// letters, as they do at first.
TakeEdit drawnEdit({bool named = true}) {
  final names = [
    for (final (part, (name, length)) in _parts.indexed)
      for (var i = 0; i < length; i++)
        (part, named ? name : String.fromCharCode(0x41 + part % 5)),
  ];
  return TakeEdit(
    source: drawnSource,
    sampleRate: rate,
    frames: names.length * round,
    bars: 4,
    tracks: [
      for (final (index, name) in _drawn.keys.indexed)
        EditTrack(
          name: name,
          channel: index < _looped ? index : null,
          input: index == voice ? 0 : null,
          lanes: [
            EditLane(
              files: ['$name.wav'],
              dry: index < _looped ? '$name-dry.wav' : null,
            ),
          ],
        ),
    ],
    columns: [
      for (final (column, (part, name)) in names.indexed)
        EditColumn(
          part: part,
          name: name,
          start: column * round,
          length: round,
          roundLength: round,
          cells: [
            for (final (index, row) in _drawn.values.indexed)
              if (index >= _looped)
                EditCell(on: true, from: column * round)
              else
                EditCell(
                  on: row[column] == 'x',
                  dry: row[column] == 'm',
                  // An empty square has what it played elsewhere.
                  from:
                      (row[column] == '.' ? row.indexOf('x') : column) * round,
                ),
          ],
        ),
    ],
  );
}

/// [drawnEdit] with the levels, places and timing of the drawing.
TakeEdit drawnMix() {
  const levels = [1.3, -1.4, -.9, -2.3, -5.6, -5.0, -8.2, -2.3];
  const pans = [0.0, 0.0, -.32, .32, .44, 0.0, 0.0, -.2];
  var edit = drawnEdit().mixTrack(bass, late: 72 * rate ~/ 1000);
  for (final (track, level) in levels.indexed) {
    edit = edit.mixTrack(
      track,
      level: math.pow(10, level / 20).toDouble(),
      pan: pans[track],
    );
  }
  return edit;
}

/// A take of two inputs without a loop.
TakeEdit looseEdit({int length = 13 * round}) => TakeEdit(
  source: drawnSource,
  sampleRate: rate,
  frames: length,
  tracks: const [
    EditTrack(
      name: 'Guitar',
      lanes: [
        EditLane(files: ['a.wav']),
      ],
    ),
    EditTrack(
      name: 'Voice',
      lanes: [
        EditLane(files: ['b.wav']),
      ],
    ),
  ],
  columns: [
    EditColumn(
      part: 0,
      name: '',
      start: 0,
      length: length,
      cells: const [EditCell(on: true, from: 0), EditCell(on: true, from: 0)],
    ),
  ],
);

/// A picture of [track] that is silent where it does not play in [drawnEdit].
EditPicture drawnPicture(int track, {required bool dry}) {
  const perColumn = 1000;
  const perBeat = 62.5;
  final row = _drawn.values.elementAt(track);
  return EditPicture(
    framesPerPeak: round ~/ perColumn,
    peaks: [
      for (var at = 0; at < perColumn * row.length; at++)
        if (row[at ~/ perColumn] == '.')
          0
        else
          switch ((at % perBeat, at % perColumn ~/ perBeat)) {
            // Hits that fade, some of them quieter.
            (final into, final beat) when track.isEven =>
              (220 / (1 + into / 9) * (beat * (track + 2) % 7 + 1) / 7).round(),
            // Long notes.
            (final into, final beat) =>
              into > 50 ? 0 : 90 + beat * (track + 3) % 7 * 18,
          },
    ],
  );
}
