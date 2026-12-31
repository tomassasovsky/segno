import 'dart:convert';
import 'dart:io';

import 'package:daw_export/daw_export.dart';
import 'package:test/test.dart';

import 'helpers/fx_log.dart';
import 'helpers/take_log.dart';

const _frames = 480000;

Map<String, Object?> _drive(String slot, {bool? enabled}) => {
  'type': 1,
  'params': [0.5, 0.8],
  'slotId': slot,
  'enabled': ?enabled,
};

Map<String, Object?> _delay(String slot) => {
  'type': 3,
  'params': [0.1, 0.2, 0.3],
  'slotId': slot,
};

/// A track that plays from the first frame to the last.
Map<String, Object?> _track({
  List<Object?> effects = const [],
  bool chainEnabled = true,
  int lanes = 1,
}) => {
  'channel': 0,
  'state': 'playing',
  'lanes': [
    for (var lane = 0; lane < lanes; lane++)
      {
        'lane': lane,
        'effects': [if (lane == 0) ...effects],
        'chainEnabled': chainEnabled,
      },
  ],
};

/// A pedal by its slot, type, whether it is on, and its settings.
Object _seen(RecordedPedal pedal) => (
  pedal.entry['slotId'],
  pedal.entry['type'],
  pedal.entry['enabled'],
  (pedal.entry['params'] as List<double>?)?.join(' '),
);

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('take-pedals'));
  tearDown(() => dir.deleteSync(recursive: true));

  void take({
    required Map<String, Object?> track,
    List<RawLogEntry>? log = const [],
    List<Map<String, Object?>> own = const [],
    List<Map<String, Object?>> end = const [],
    int version = 30,
  }) {
    File('${dir.path}/performance.json').writeAsStringSync(
      jsonEncode({
        'sample_rate': 48000,
        'capture_frames': _frames,
        'armSnapshot': {
          'tempoBpm': 120,
          'tracks': [track],
          'trackChains': own,
        },
        'disarmSnapshot': {
          'tempoBpm': 120,
          'tracks': [track],
          'chains': end,
        },
      }),
    );
    if (log != null) {
      TakeLog.write(dir.path, [TakeLog.armed(), ...log], version: version);
    }
  }

  TakeTrackPedals read() =>
      TakePedalsReader.read(dir.path).single as TakeTrackPedals;

  test('reads the pedals of a lane and of the track, with what each did', () {
    take(
      track: _track(effects: [_drive('a')], lanes: 2),
      own: [
        {
          'channel': 0,
          'effects': [_delay('b')],
        },
      ],
      end: [
        {'channel': 0, 'lane': 0, 'input': 4},
      ],
      log: [
        FxLog.laneParam(100, 0, 0, 0, 1, 0.25),
        FxLog.laneEnabled(200, 0, -1, 0, on: false),
        FxLog.laneParam(300, 1, 0, 0, 1, 0.75),
        FxLog.laneEnabled(400, 0, -1, 0, on: true),
      ],
    );

    final track = read();
    expect(track.channel, 0);
    expect(track.ownLogged, isTrue);
    expect(
      [for (final l in track.lanes) (l.lane, l.input)],
      [(0, 4), (1, null)],
    );
    expect(track.lanes.last.pedals, isEmpty);
    final lane = track.lanes.first.pedals.single;
    expect(_seen(lane), ('a', 1, true, '0.5 0.8'));
    expect(lane.switches, isEmpty);
    expect(lane.settings, [(frame: 100, param: 1, value: 0.25)]);
    final own = track.own.single;
    expect(_seen(own), ('b', 3, true, '0.1 0.2 0.3'));
    expect(own.switches, [(frame: 200, on: false), (frame: 400, on: true)]);
    expect(own.settings, isEmpty);
  });

  test('a pedal is on while it is heard, whatever switched it', () {
    take(
      track: _track(effects: [_drive('a', enabled: false), _delay('b')]),
      log: [
        FxLog.laneChain(100, 0, 0, on: false),
        FxLog.laneEnabled(200, 0, 0, 0, on: true),
        FxLog.laneChain(300, 0, 0, on: true),
      ],
    );

    final [drive, delay] = read().lanes.single.pedals;
    expect(_seen(drive), ('a', 1, false, '0.5 0.8'));
    expect(drive.switches, [(frame: 300, on: true)]);
    expect(_seen(delay), ('b', 3, true, '0.1 0.2 0.3'));
    expect(delay.switches, [(frame: 100, on: false), (frame: 300, on: true)]);
  });

  test('a rack that was off leaves its pedals off, not the rack', () {
    take(
      track: _track(
        effects: [
          {
            ..._drive('a', enabled: false),
            'rack': {'id': 'r', 'name': 'Rack', 'bypassed': true},
          },
        ],
      ),
    );

    expect(read().lanes.single.pedals.single.entry, {
      ..._drive('a', enabled: false),
      'rack': {'id': 'r', 'name': 'Rack'},
    });
  });

  test('what is logged at the first frame is how the take begins', () {
    take(
      track: _track(effects: [_drive('a')]),
      log: [
        FxLog.laneParam(0, 0, 0, 0, 0, 0.25),
        FxLog.laneEnabled(0, 0, 0, 0, on: false),
      ],
    );

    final pedal = read().lanes.single.pedals.single;
    expect(_seen(pedal), ('a', 1, false, '0.25 0.8'));
    expect(pedal.switches, isEmpty);
    expect(pedal.settings, isEmpty);
  });

  test('reads the pedals that sounded longest', () {
    // The delay stood longest, but the track was stopped for most of it.
    take(
      track: _track(effects: [_drive('a')]),
      end: [
        {
          'channel': 0,
          'lane': 0,
          'effects': [_delay('b')],
        },
      ],
      log: [
        TakeLog.edge(110000, 0, playing: false),
        FxLog.laneEntry(100000, 0, 0, 0, 3),
      ],
    );

    expect(_seen(read().lanes.single.pedals.single), ('a', 1, true, '0.5 0.8'));
  });

  test('names the pedals of a track that was recorded in the take', () {
    take(
      track: {'channel': 0, 'state': 'empty', 'lanes': <Object?>[]},
      end: [
        {
          'channel': 0,
          'lane': 0,
          'input': 2,
          'effects': [_delay('b'), _delay('c')],
        },
      ],
      log: [
        TakeLog.recordStart(1000, 0),
        FxLog.laneCount(2000, 0, 0, 2),
        FxLog.laneEntry(2000, 0, 0, 0, 3),
        FxLog.laneEntry(2000, 0, 0, 1, 3, on: false),
        FxLog.laneParam(2000, 0, 0, 1, 0, 0.75),
        TakeLog.recordEnd(50000, 0),
        TakeLog.edge(50000, 0, playing: true),
        TakeLog.laneCount(50000, 0, 1),
      ],
    );

    final lane = read().lanes.single;
    expect(lane.input, 2);
    expect(
      [for (final p in lane.pedals) _seen(p)],
      [('b', 3, true, '0.35 0.35 0.35'), ('c', 3, false, '0.75 0.35 0.35')],
    );
  });

  test('a pedal that no snapshot has is its type', () {
    take(
      track: _track(),
      log: [
        FxLog.laneCount(1000, 0, 0, 1),
        FxLog.laneEntry(1000, 0, 0, 0, 3, placement: 0.5),
      ],
    );

    expect(read().lanes.single.pedals.single.entry, {
      'type': 3,
      'enabled': true,
      'params': [0.35, 0.35, 0.35],
      'channels': {
        'input': 'stereo',
        'output': 'stereo',
        'placement': 0.5,
        'level': 1.0,
      },
    });
  });

  test('a pedal that stays when another comes keeps what was done to it', () {
    take(
      track: _track(effects: [_drive('a')]),
      log: [
        FxLog.laneEnabled(1000, 0, 0, 0, on: false),
        FxLog.laneCount(2000, 0, 0, 2),
        FxLog.laneEntry(2000, 0, 0, 0, 3),
        FxLog.laneEntry(2000, 0, 0, 1, 1, on: false),
        FxLog.laneParam(2000, 0, 0, 1, 0, 0.5),
        FxLog.laneParam(2000, 0, 0, 1, 1, 0.8),
      ],
    );

    final [delay, drive] = read().lanes.single.pedals;
    expect(delay.entry['type'], 3);
    expect(delay.switches, isEmpty);
    expect(drive.entry['slotId'], 'a');
    expect(drive.switches, [(frame: 1000, on: false)]);
  });

  test('another pedal of the same type is not the one before it', () {
    Map<String, Object?> racked(Map<String, Object?> entry, String rack) => {
      ...entry,
      'rack': {'id': rack, 'name': rack},
    };
    const loud = {
      'input': 'stereo',
      'output': 'stereo',
      'placement': 0.0,
      'level': 2.0,
    };
    take(
      track: _track(
        effects: [
          racked(_drive('a1'), 'A'),
          {...racked(_delay('a2'), 'A'), 'channels': loud},
        ],
      ),
      end: [
        {
          'channel': 0,
          'lane': 0,
          'effects': [racked(_delay('b1'), 'B')],
        },
      ],
      log: [
        FxLog.laneParam(1000, 0, 0, 1, 0, 0.75),
        FxLog.laneCount(432000, 0, 0, 1),
        FxLog.laneEntry(432000, 0, 0, 0, 3),
        FxLog.laneParam(432000, 0, 0, 0, 0, 0.25),
        FxLog.laneEntry(432000, 0, 0, 1, 0),
      ],
    );

    final [drive, delay] = read().lanes.single.pedals;
    expect(_seen(drive), ('a1', 1, true, '0.5 0.8'));
    expect(_seen(delay), ('a2', 3, true, '0.1 0.2 0.3'));
    expect(delay.entry['rack'], {'id': 'A', 'name': 'A'});
    expect(delay.entry['channels'], loud);
    expect(delay.settings, [(frame: 1000, param: 0, value: 0.75)]);
  });

  test('the last pedals are in the racks they ended in', () {
    Map<String, Object?> entry(String slot, String? rack) => {
      ..._drive(slot),
      if (rack != null) 'rack': {'id': rack, 'name': rack},
    };
    take(
      track: _track(effects: [entry('a', 'A'), _delay('b')]),
      end: [
        {
          'channel': 0,
          'lane': 0,
          'effects': [_delay('b'), entry('a', null)],
        },
      ],
      log: [
        FxLog.laneCount(1000, 0, 0, 2),
        FxLog.laneEntry(1000, 0, 0, 0, 3, input: 3),
        for (final (p, value) in const [0.1, 0.2, 0.3].indexed)
          FxLog.laneParam(1000, 0, 0, 0, p, value),
        FxLog.laneEntry(1000, 0, 0, 1, 1),
        FxLog.laneParam(1000, 0, 0, 1, 0, 0.5),
        FxLog.laneParam(1000, 0, 0, 1, 1, 0.8),
      ],
    );

    final [delay, drive] = read().lanes.single.pedals;
    expect(_seen(delay), ('b', 3, true, '0.1 0.2 0.3'));
    // What it was given in its new place is what it had while it was heard.
    expect((delay.entry['channels'] as Map)['input'], 'monoSum');
    expect(_seen(drive), ('a', 1, true, '0.5 0.8'));
    expect(drive.entry, isNot(contains('rack')));
    expect([...delay.settings, ...drive.settings], isEmpty);
  });

  test('a pedal that no snapshot has keeps its place and its rack', () {
    take(
      track: _track(),
      log: [
        FxLog.laneCount(1000, 0, 0, 4, pre: 2),
        FxLog.laneEntry(1000, 0, 0, 0, 1, rack: 1),
        FxLog.laneEntry(1000, 0, 0, 1, 3, rack: 2),
        FxLog.laneEntry(1000, 0, 0, 2, 1, rack: 3),
        FxLog.laneEntry(1000, 0, 0, 3, 3),
        FxLog.laneCount(400000, 0, 0, 0),
        for (var s = 0; s < 4; s++) FxLog.laneEntry(400000, 0, 0, s, 0),
      ],
    );

    final entries = [
      for (final pedal in read().lanes.single.pedals) pedal.entry,
    ];
    expect(
      [for (final e in entries) e['placement']],
      ['pre', 'pre', null, null],
    );
    final racks = [for (final e in entries) (e['rack'] as Map?)?['id']];
    expect(racks[0], isNotNull);
    expect(racks[1], racks[0]);
    expect(racks[2], isNot(anyOf(isNull, racks[0])));
    expect(racks[3], isNull);
  });

  test('a pedal that came into a rack and left it was in that rack', () {
    const rack = {'id': 'A', 'name': 'A'};
    take(
      track: _track(
        effects: [
          {..._drive('a'), 'rack': rack},
        ],
      ),
      log: [
        FxLog.laneCount(1000, 0, 0, 2),
        FxLog.laneEntry(1000, 0, 0, 0, 1, renewed: false, rack: 1),
        FxLog.laneEntry(1000, 0, 0, 1, 3, rack: 2),
        FxLog.laneCount(400000, 0, 0, 1),
        FxLog.laneEntry(400000, 0, 0, 0, 1, renewed: false, rack: 3),
        FxLog.laneEntry(400000, 0, 0, 1, 0),
      ],
    );

    expect(
      [for (final p in read().lanes.single.pedals) p.entry['rack']],
      [rack, rack],
    );
  });

  test('a pedal that no snapshot has says how long its list is', () {
    take(
      track: _track(),
      log: [
        FxLog.laneCount(1000, 0, 0, 3),
        FxLog.laneEntry(1000, 0, 0, 0, 26),
        FxLog.laneEntry(1000, 0, 0, 1, 31),
        FxLog.laneEntry(1000, 0, 0, 2, 1),
      ],
    );

    expect(
      [for (final p in read().lanes.single.pedals) p.entry['choices']],
      [20, 19, null],
    );
  });

  test('the pedals of a chain that was off were off', () {
    take(track: _track(effects: [_drive('a')], chainEnabled: false));
    expect(_seen(read().lanes.single.pedals.single), (
      'a',
      1,
      false,
      '0.5 0.8',
    ));
  });

  test('tells two pedals of the same type and settings apart', () {
    take(
      track: _track(),
      log: [
        FxLog.laneCount(1000, 0, 0, 2),
        FxLog.laneEntry(1000, 0, 0, 0, 3),
        FxLog.laneEntry(1000, 0, 0, 1, 3),
        FxLog.laneEnabled(2000, 0, 0, 1, on: false),
      ],
    );

    expect(
      [for (final pedal in read().lanes.single.pedals) pedal.switches],
      [
        isEmpty,
        [(frame: 2000, on: false)],
      ],
    );
  });

  test('does not name pedals after others that the take ended with', () {
    take(
      track: _track(),
      end: [
        {
          'channel': 0,
          'lane': 0,
          'effects': [_drive('a')],
        },
      ],
      log: [FxLog.laneCount(1000, 0, 0, 1), FxLog.laneEntry(1000, 0, 0, 0, 3)],
    );

    final entry = read().lanes.single.pedals.single.entry;
    expect(entry['type'], 3);
    expect(entry['slotId'], isNull);
  });

  test('a track that was never heard has the pedals that stood longest', () {
    take(
      track: {
        ..._track(effects: [_drive('a')]),
        'state': 'stopped',
      },
      log: [FxLog.laneCount(1000, 0, 0, 1), FxLog.laneEntry(1000, 0, 0, 0, 3)],
    );
    expect(read().lanes.single.pedals.single.entry['type'], 3);
  });

  test('what is logged after the end of the take is not in it', () {
    take(
      track: _track(effects: [_drive('a')]),
      log: [FxLog.laneEnabled(_frames, 0, 0, 0, on: false)],
    );
    expect(read().lanes.single.pedals.single.switches, isEmpty);
  });

  test('a pedal has the level that it had while it was heard', () {
    take(
      track: _track(effects: [_drive('a')]),
      log: [
        FxLog.laneCount(1000, 0, 0, 2),
        FxLog.laneEntry(1000, 0, 0, 0, 1, renewed: false, level: 0.5),
        FxLog.laneEntry(1000, 0, 0, 1, 3),
      ],
    );

    final drive = read().lanes.single.pedals.first.entry;
    expect(drive['slotId'], 'a');
    expect((drive['channels'] as Map?)?['level'], 0.5);
  });

  test('without a log the pedals are those that the take began with', () {
    take(
      track: _track(effects: [_drive('a')]),
      own: [
        {
          'channel': 0,
          'effects': [_delay('b')],
        },
      ],
      log: null,
    );

    final track = read();
    expect(track.ownLogged, isFalse);
    expect(_seen(track.lanes.single.pedals.single), ('a', 1, true, '0.5 0.8'));
    expect(track.own.single.entry['slotId'], 'b');
  });

  test('a log from before whole tracks were in it says so', () {
    take(track: _track(), version: 29);
    expect(read().ownLogged, isFalse);
  });

  test('a log from a newer Segno is not read', () {
    take(
      track: _track(effects: [_drive('a')]),
      version: TakeTimelineReader.newestLogVersion + 1,
    );
    expect(TakePedalsReader.read(dir.path), isEmpty);
  });

  group('an input that was recorded live', () {
    void live({
      List<RawLogEntry> log = const [],
      List<int> inputs = const [2],
      List<int> clean = const [2],
      int version = TakeTimelineReader.newestLogVersion,
      int? lost,
    }) {
      File('${dir.path}/performance.json').writeAsStringSync(
        jsonEncode({
          'sample_rate': 48000,
          'capture_frames': _frames,
          'channel_layout': {'captured_inputs': inputs},
          'log_overruns': ?lost,
          'parts': [
            for (final input in clean) {'stream': 100 + input},
          ],
          'armSnapshot': {
            'tempoBpm': 120,
            'tracks': <Object>[],
            'monitors': [
              {
                'input': 1,
                'effects': [_delay('other')],
              },
              {
                'input': 2,
                'effects': [_drive('a')],
              },
            ],
          },
        }),
      );
      TakeLog.write(dir.path, [TakeLog.armed(), ...log], version: version);
    }

    List<TakeInputPedals> inputs() =>
        TakePedalsReader.read(dir.path).cast<TakeInputPedals>();

    test('has its pedals, with what each did', () {
      live(
        log: [
          FxLog.inputHeard(0, 2, open: true),
          FxLog.laneParam(100, 2, -2, 0, 1, 0.25),
          FxLog.laneEnabled(200, 2, -2, 0, on: false),
          // Of another input, and of track 3.
          FxLog.laneEnabled(300, 1, -2, 0, on: true),
          FxLog.laneEnabled(300, 2, -1, 0, on: true),
        ],
      );

      final TakeInputPedals(:input, :pedals) = inputs().single;
      expect(input, 2);
      expect(_seen(pedals.single), ('a', 1, true, '0.5 0.8'));
      expect(pedals.single.settings, [(frame: 100, param: 1, value: 0.25)]);
      expect(pedals.single.switches, [(frame: 200, on: false)]);
    });

    test('has the pedals that were heard longest', () {
      live(
        log: [
          FxLog.inputHeard(0, 2, open: true),
          FxLog.inputHeard(1000, 2, open: false),
          // A delay took the place of the drive while nobody heard it.
          FxLog.laneEntry(2000, 2, -2, 0, 3),
          FxLog.laneCount(2000, 2, -2, 1),
          FxLog.inputHeard(400000, 2, open: true),
        ],
      );
      expect(inputs().single.pedals.single.entry['type'], 3);

      live(
        log: [
          FxLog.inputHeard(0, 2, open: true),
          FxLog.inputHeard(1000, 2, open: false),
          FxLog.laneEntry(2000, 2, -2, 0, 3),
          FxLog.laneCount(2000, 2, -2, 1),
        ],
      );
      expect(inputs().single.pedals.single.entry['type'], 1);
    });

    test('is not there when it cannot be heard again', () {
      final heard = [
        FxLog.inputHeard(0, 2, open: true),
        FxLog.inputHeard(0, 32, open: true),
      ];
      live(log: heard);
      expect(inputs(), hasLength(1));

      // Nobody heard it, or the take does not know.
      live();
      expect(inputs(), isEmpty);
      live(log: heard, version: 30);
      expect(inputs(), isEmpty);
      live(log: heard, lost: 3);
      expect(inputs(), isEmpty);
      // No clean recording, and one that has both sides of an instrument in
      // one.
      live(log: heard, clean: const [1]);
      expect(inputs(), isEmpty);
      live(log: heard, inputs: const [32], clean: const [32]);
      expect(inputs(), isEmpty);
    });
  });

  test('a folder without a take has none', () {
    expect(TakePedalsReader.read(dir.path), isEmpty);
  });
}
