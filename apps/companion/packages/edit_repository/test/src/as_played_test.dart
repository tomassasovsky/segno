import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/grid.dart';

/// The frames of a loop, at 2000 a second.
const int _loop = round;

TakeLoop _loopAt(int start, {int length = _loop, int? bars = 1}) => TakeLoop(
  start: start,
  length: length,
  fullLength: _loop,
  num: 3,
  den: 4,
  bpm: bars == null ? null : 90,
  bars: bars,
);

TakeTrack _track(
  int channel,
  List<FrameRange> sounding, {
  List<FrameRange>? playing,
  List<double> pans = const [0],
}) => TakeTrack(
  channel: channel,
  name: 'Loop $channel',
  lanes: [
    for (final (lane, pan) in pans.indexed) TakeLane(lane: lane, pan: pan),
  ],
  playing: playing ?? sounding,
  sounding: sounding,
);

FrameRange _loops(int from, int to) => (from: from * _loop, to: to * _loop);

EditTake _take({
  required int frames,
  required List<TakeLoop> loops,
  required List<TakeTrack> tracks,
  List<TakeInput> inputs = const [],
  Set<int> inputsWithoutFile = const {},
}) => EditTake(
  source: gridSource,
  timeline: TakeTimeline(
    sampleRate: 2000,
    frames: frames,
    logVersion: 29,
    loops: loops,
    noLoops: loops.isEmpty ? NoLoopsReason.noLoop : null,
    tracks: tracks,
    inputs: inputs,
  ),
  mix: const ['master-001.wav', 'master-002.wav'],
  tracks: {
    for (final track in tracks)
      track.channel: (
        heard: null,
        lanes: [
          for (final lane in track.lanes)
            EditLane(files: ['wet-${lane.lane}.wav'], pan: lane.pan),
        ],
      ),
  },
  inputs: {
    for (final input in inputs)
      if (!inputsWithoutFile.contains(input.input))
        input.input: ['input-${input.input}-001.wav'],
  },
);

void main() {
  group('asPlayed', () {
    test('gives the parts that the drawing gives', () {
      // The loops that sound in each part of its fixture, and its columns.
      const parts = [
        ({2}, 1),
        ({1, 2}, 2),
        ({0, 1, 2}, 2),
        ({0, 1, 2}, 2),
        ({1, 2}, 1),
        ({0, 1, 2, 3}, 2),
        ({0, 1, 2, 3}, 2),
        ({2, 3}, 1),
      ];
      final sets = [
        for (final (loops, columns) in parts)
          for (var column = 0; column < columns; column++) loops,
      ];
      final take = _take(
        frames: sets.length * _loop,
        loops: [
          for (var column = 0; column < sets.length; column++)
            _loopAt(column * _loop),
        ],
        tracks: [
          for (var channel = 0; channel < 4; channel++)
            _track(channel, [
              for (final (column, loops) in sets.indexed)
                if (loops.contains(channel)) _loops(column, column + 1),
            ]),
        ],
        // Played live: it makes no part.
        inputs: const [TakeInput(input: 0, name: 'Voice')],
      );

      final edit = asPlayed(take);

      expect(
        [for (final part in edit.parts) '${part.label}${part.length}'],
        ['A1', 'B2', 'C4', 'B1', 'D4', 'E1'],
      );
      expect(
        [
          for (final part in edit.parts)
            if (edit.changeAt(part.from) case (:final added, :final removed))
              if (added.isEmpty)
                '- ${removed.map((track) => track.channel).join(',')}'
              else
                '+ ${added.map((track) => track.channel).join(',')}',
        ],
        ['+ 2', '+ 1', '+ 0', '- 0', '+ 0,3', '- 0,1'],
      );
    });

    test('keeps what is outside of the loops', () {
      final edit = asPlayed(
        _take(
          frames: 20000,
          loops: [
            _loopAt(1000),
            // It was stopped, and began again.
            _loopAt(5000, length: 1500),
            _loopAt(8000),
            // A slip of the clock is no column.
            _loopAt(12050),
          ],
          tracks: [
            _track(0, [(from: 1000, to: 6500), (from: 8000, to: 16050)]),
          ],
        ),
      );

      expect(
        [
          for (final column in edit.columns)
            (column.start, column.length, column.roundLength, column.name),
        ],
        [
          (0, 1000, null, ''),
          (1000, 4000, 4000, 'A'),
          (5000, 1500, 4000, 'A'),
          (6500, 1500, null, ''),
          (8000, 4050, 4000, 'A'),
          (12050, 4000, 4000, 'A'),
          (16050, 3950, null, ''),
        ],
      );
      expect(edit.columns[2].barsOf(4).last, (from: 1000, to: 1500));
      expect(edit.columns[4].barsOf(4).last, (from: 3000, to: 4050));
      expect(edit.columns[3].barsOf(4), [(from: 0, to: 1500)]);
      // Not one cut in all of it.
      expect(runsOf(edit, 0).single.length, 20000);
    });

    test('knows what sounds when a loop is brought in', () {
      final edit = asPlayed(
        _take(
          frames: 5 * _loop,
          loops: [
            for (var column = 0; column < 5; column++)
              _loopAt(column * _loop, length: column == 2 ? _loop ~/ 2 : _loop),
          ],
          tracks: [
            // Not there, then heard, then muted, then stopped.
            _track(0, [_loops(1, 3)], playing: [_loops(1, 4)]),
            // Never heard, and running once.
            _track(1, [], playing: [_loops(1, 2)]),
            // It never ran.
            _track(2, []),
          ],
        ),
      );

      expect(edit.tracks.map((track) => track.channel), [0, 1]);
      // Without the gap after the loop that was stopped half way.
      final rounds = [
        for (final column in edit.columns)
          if (column.roundLength != null) column,
      ];
      expect(
        [
          for (final column in rounds)
            if (column.cells[0] case EditCell(
              :final on,
              :final from,
              :final dry,
            ))
              (on, from ~/ _loop, dry),
        ],
        [
          (false, 1, false),
          (true, 1, false),
          (true, 2, false),
          (false, 3, true),
          // The one before it was stopped half way.
          (false, 1, false),
        ],
      );
      expect(rounds[4].cells[1].from, _loop);
      expect(rounds[4].cells[1].dry, isTrue);
    });

    test('takes the only pass there is, also a short one', () {
      final edit = asPlayed(
        _take(
          frames: 2 * _loop,
          loops: [_loopAt(0, length: 2000), _loopAt(_loop)],
          tracks: [
            _track(0, [(from: 0, to: 2000)]),
          ],
        ),
      );

      expect(edit.columns.last.cells.single.from, 0);
    });

    test('has the frames of the trim, and no bars where a loop is cut', () {
      final edit = asPlayed(
        _take(
          frames: 3 * _loop,
          loops: [for (var loop = 0; loop < 3; loop++) _loopAt(loop * _loop)],
          tracks: [
            _track(0, [_loops(0, 3)]),
          ],
        ),
        trim: (from: 1000, to: 9000),
      );

      expect(edit.length, 8000);
      expect(
        [for (final it in edit.columns) (it.start, it.length, it.roundLength)],
        [(1000, 3000, null), (4000, 4000, 4000), (8000, 1000, 4000)],
      );
      expect(edit.columns.map((column) => column.name), ['A', 'A', 'A']);
    });

    test('has the bars of the console, or guesses them', () {
      EditTake take({required int? bars}) => _take(
        frames: 2 * _loop,
        loops: [
          _loopAt(0, bars: bars),
          _loopAt(_loop, bars: bars),
        ],
        tracks: [
          _track(0, [_loops(0, 2)]),
        ],
      );

      final known = asPlayed(take(bars: 1));
      final guessed = asPlayed(take(bars: null));

      expect((known.bars, known.beats, known.beatChecked), (1, 3, true));
      // Two seconds: one bar at 120.
      expect((guessed.bars, guessed.beats), (1, 4));
      expect(guessed.beatChecked, isFalse);
    });

    test('guesses more bars for a long loop', () {
      final edit = asPlayed(
        _take(
          frames: 30000,
          loops: const [
            TakeLoop(
              start: 0,
              length: 30000,
              fullLength: 30000,
              num: 4,
              den: 4,
              bpm: null,
              bars: null,
            ),
          ],
          tracks: const [],
        ),
      );

      // 15 seconds.
      expect((edit.bars, edit.bpm), (8, 128));
    });

    test('puts each lane beside its track, and sets the gains', () {
      final edit = asPlayed(
        _take(
          frames: _loop,
          loops: [_loopAt(0)],
          tracks: [
            _track(3, [_loops(0, 1)], pans: [-0.5, 0.25]),
          ],
          inputs: const [
            TakeInput(input: 1, name: 'Voice'),
            TakeInput(input: 2, name: 'Keys'),
            TakeInput(input: 3, name: 'Guitar', hasPedals: true),
          ],
          inputsWithoutFile: {2},
        ),
        trackGains: {3: 0.5},
        inputGains: {1: 2},
      );

      final [loop, voice, live] = edit.tracks;

      expect((loop.name, loop.channel, loop.isLive), ('Loop 3', 3, false));
      expect((loop.level, loop.pan), (0.5, -0.5));
      expect(loop.lanes.map((lane) => lane.pan), [0, 0.75]);
      // A remade sound has these places in it.
      expect(loop.remadePan, 0.5);
      expect((voice.name, voice.isLive, voice.level), ('Voice', true, 2));
      // The console makes what it can again, at the place it was heard at.
      expect(
        (loop.place, voice.place, live.place),
        ('track:3', null, 'input:3'),
      );
      expect((live.isLive, live.pan, live.remadePan), (true, 0, 0));
    });

    test('has a remade sound at the place that all lanes have', () {
      final take = _take(
        frames: _loop,
        loops: [_loopAt(0)],
        tracks: [
          _track(3, [_loops(0, 1)], pans: [1, 1]),
        ],
      );
      for (final heard in [null, 'heard.wav']) {
        final (heard: _, :lanes) = take.tracks[3]!;
        take.tracks[3] = (heard: heard, lanes: lanes);
        final EditTrack(:pan, :remadePan) = asPlayed(take).tracks.single;
        expect(pan, heard == null ? 1 : 0);
        expect(pan + remadePan, 1);
      }
    });

    test('has one column without a loop, in which all sounds', () {
      final edit = asPlayed(
        _take(
          frames: 9000,
          loops: [],
          tracks: [_track(0, []), _track(1, [])],
          inputs: const [TakeInput(input: 0, name: 'Voice')],
        ),
        trim: (from: 2000, to: 8000),
        trackGains: {1: 0.5},
      );

      final column = edit.columns.single;
      expect((column.name, column.start, column.length), ('', 2000, 6000));
      expect(column.roundLength, isNull);
      expect(
        column.cells,
        List.filled(3, const EditCell(on: true, from: 2000)),
      );
      expect(edit.tracks.map((track) => track.level), [1, 0.5, 1]);
    });

    test('names the track of a stem that the log does not know', () {
      final edit = asPlayed(
        EditTake(
          source: gridSource,
          timeline: _take(frames: 9000, loops: [], tracks: []).timeline,
          mix: const [],
          tracks: const {
            1: (
              heard: null,
              lanes: [
                EditLane(files: ['wet.wav']),
              ],
            ),
          },
          inputs: const {},
        ),
      );

      expect(edit.tracks.single.name, 'Track 2');
    });

    test('has a letter for each of many parts', () {
      const count = 28;
      final edit = asPlayed(
        _take(
          frames: count * _loop,
          loops: [
            for (var column = 0; column < count; column++)
              _loopAt(column * _loop),
          ],
          tracks: [
            for (var channel = 0; channel < count; channel++)
              _track(channel, [_loops(channel, channel + 1)]),
          ],
        ),
      );

      expect(edit.columns.map((column) => column.name).skip(24), [
        'Y',
        'Z',
        'AA',
        'AB',
      ]);
    });
  });

  group('mixOf', () {
    test('is what came out of the console, in the trim', () {
      final edit = mixOf(
        _take(frames: 9000, loops: [_loopAt(0)], tracks: []),
        trim: (from: 100, to: 700),
      );

      expect(edit.tracks.single.lanes.single.files, [
        'master-001.wav',
        'master-002.wav',
      ]);
      expect((edit.length, runsOf(edit, 0).single.from), (600, 100));
    });
  });

  group(EditTake, () {
    test('wholeLoops keeps a loop with more than an eighth in the trim', () {
      final take = _take(
        frames: 20000,
        loops: [
          for (var loop = 0; loop < 3; loop++) _loopAt(1000 + loop * _loop),
        ],
        tracks: [],
      );

      // Of loops from 1000 to 5000, 9000 and 13000.
      expect(take.wholeLoops((from: 4000, to: 9400)), (from: 1000, to: 9000));
      expect(take.wholeLoops((from: 4600, to: 9600)), (from: 5000, to: 13000));
      // Outside of them it is exact.
      expect(take.wholeLoops((from: 300, to: 15000)), (from: 300, to: 15000));
      // Too short for a loop.
      expect(take.wholeLoops((from: 4700, to: 5100)), (from: 4700, to: 5100));
    });
  });
}
