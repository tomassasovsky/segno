import 'dart:convert';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show BuiltInEffect, FxPlacement, TrackEffectType, encodeTrackEffects;
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/take_boards.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';

/// An entry as a take holds it.
Map<String, dynamic> _entry(
  TrackEffectType type, {
  String? slot,
  List<double>? params,
  bool on = true,
  FxPlacement placement = FxPlacement.post,
  String? rack,
}) {
  final [entry as Map<String, dynamic>] = jsonDecode(
    encodeTrackEffects([
      BuiltInEffect(
        type: type,
        params: params,
        enabled: on,
        slotId: slot,
        placement: placement,
      ),
    ]),
  ) as List<dynamic>;
  return {
    ...entry,
    if (rack != null) 'rack': {'id': rack, 'name': rack},
  };
}

RecordedPedal _drive({
  String? slot = 'drive',
  FxPlacement placement = FxPlacement.post,
  List<({int frame, bool on})> switches = const [],
  List<({int frame, int param, double value})> settings = const [],
}) => RecordedPedal(
  entry: _entry(
    TrackEffectType.drive,
    slot: slot,
    params: [0.5, 0.75],
    placement: placement,
  ),
  switches: switches,
  settings: settings,
);

RecordedPedal _reverb({String slot = 'reverb', bool on = true}) =>
    RecordedPedal(
      entry: _entry(TrackEffectType.reverb, slot: slot, on: on),
    );

TakeTrackPedals _track({
  List<List<RecordedPedal>> lanes = const [[]],
  List<RecordedPedal> own = const [],
  bool ownLogged = true,
  bool knowsInputs = true,
  bool isTogether = true,
}) => TakeTrackPedals(
  channel: 2,
  lanes: [
    for (final (i, pedals) in lanes.indexed)
      TakeLanePedals(
        lane: i,
        input: knowsInputs ? i + 4 : null,
        pedals: pedals,
      ),
  ],
  own: own,
  ownLogged: ownLogged,
  isTogether: isTogether,
);

void main() {
  group('$TakeBoards', () {
    final l10n = AppLocalizationsEn();
    late TakeBoards boards;

    setUp(() => boards = TakeBoards());

    TakeBoard taken(TakeTrackPedals track) =>
        boards.boardsOf('take', [track], l10n)['track:2']!;

    TakeBoard asked(
      TakeTrackPedals track,
      Map<String, List<TakePedal>> chains,
    ) => boards.boardWith('take', track, PedalsAsk(chains), l10n);

    /// What the engine is asked to make for [board].
    Map<String, dynamic> specOf(TakeBoard board, {bool unmuted = false}) {
      final names = board.sound!;
      final remake = boards.remakeOf(
        'take',
        'track:2',
        unmuted ? names.unmuted : names.played,
      )!;
      expect(remake.channel, 2);
      expect(remake.isUnmuted, unmuted);
      return jsonDecode(remake.spec) as Map<String, dynamic>;
    }

    List<int> typesIn(Object? chain) => [
      for (final effect in (chain! as Map<String, dynamic>)['effects'] as List)
        (effect as Map<String, dynamic>)['type'] as int,
    ];

    test('shows one cable for a track with one input', () {
      final board = taken(
        _track(
          lanes: [
            [_drive()],
          ],
          own: [_reverb(on: false)],
        ),
      );

      final run = board.board.runs.single;
      expect(run.input, 4);
      expect(run.chains, ['loop:2:0', 'track:2']);
      expect(
        [for (final p in run.pedals) (p.slot, p.chain, p.name, p.plugin)],
        [
          ('drive', 'loop:2:0', 'Drive', false),
          ('reverb', 'track:2', 'Reverb', false),
        ],
      );
      expect(board.knobs.pedals['drive']!.on, isTrue);
      expect(board.knobs.pedals['drive']!.values[1]!.setting, 0.75);
      expect(board.knobs.pedals['reverb']!.on, isFalse);
      // The files of the take have this sound.
      expect(board.sound, isNull);
    });

    test('changes the pedals of an input that was recorded live', () {
      final live = TakeInputPedals(
        input: 4,
        pedals: [
          _drive(switches: const [(frame: 100, on: false)]),
        ],
      );
      final board = boards.boardsOf('take', [live], l10n)['input:4']!;
      final run = board.board.runs.single;
      expect(run.input, 4);
      expect(run.chains, ['input:4']);
      expect(
        [for (final p in board.presses) (p.frame, p.slot, p.on)],
        [(100, 'drive', false)],
      );
      expect(board.sound, isNull);

      final changed = boards.boardWith(
        'take',
        live,
        const PedalsAsk({
          'input:4': [
            TakePedal('drive', values: {1: 0.25}),
          ],
        }),
        l10n,
      );
      final RemadeNames(:played, :unmuted) = changed.sound!;
      expect(unmuted, played);
      final remake = boards.remakeOf('take', 'input:4', played)!;
      expect((remake.input, remake.channel), (4, null));
      final spec = jsonDecode(remake.spec) as Map<String, dynamic>;
      expect(spec['input'], 4);
      expect(spec['moves'], [
        [100, -1, 0, -1, 0],
      ]);
      expect(typesIn(spec), [TrackEffectType.drive.code]);
    });

    test('shows a cable for each input and the one they share', () {
      final board = taken(
        _track(
          lanes: [
            [_drive()],
            [_drive(slot: 'other')],
          ],
          own: [_reverb()],
        ),
      );

      expect(
        [for (final run in board.board.runs) (run.input, run.chains.single)],
        [(4, 'loop:2:0'), (5, 'loop:2:1'), (null, 'track:2')],
      );
    });

    test('says no input that the take does not know', () {
      final board = taken(
        _track(
          lanes: [
            [_drive()],
          ],
          knowsInputs: false,
        ),
      );

      final run = board.board.runs.single;
      expect(run.input, isNull);
      expect(run.chains, ['loop:2:0', 'track:2']);
    });

    test('gives each lane its own cable when the take knows no inputs', () {
      final board = taken(
        _track(
          lanes: [
            [_drive()],
            [_drive(slot: 'other')],
          ],
          own: [_reverb()],
          knowsInputs: false,
        ),
      );

      expect(
        [for (final run in board.board.runs) (run.input, run.chains.single)],
        [(0, 'loop:2:0'), (1, 'loop:2:1'), (null, 'track:2')],
      );
    });

    test('gives every pedal an id of its own', () {
      final board = taken(
        _track(
          lanes: [
            [_drive(slot: null)],
            [_drive()],
          ],
          own: [_drive()],
        ),
      );

      expect(
        [
          for (final run in board.board.runs)
            for (final pedal in run.pedals) pedal.slot,
        ],
        ['loop:2:0-0', 'drive', 'track:2-0'],
      );
    });

    test('tells the presses of all its pedals in order', () {
      final board = taken(
        _track(
          lanes: [
            [
              _drive(
                switches: [(frame: 100, on: false), (frame: 300, on: true)],
              ),
            ],
          ],
          own: [
            RecordedPedal(
              entry: _reverb().entry,
              switches: const [(frame: 200, on: false)],
            ),
          ],
        ),
      );

      expect(board.presses, const [
        PedalPress(frame: 100, slot: 'drive', on: false),
        PedalPress(frame: 200, slot: 'reverb', on: false),
        PedalPress(frame: 300, slot: 'drive', on: true),
      ]);
    });

    test('the pedals of the take are its own sound, however they are asked '
        'for', () {
      final track = _track(
        lanes: [
          [
            _drive(switches: [(frame: 100, on: false)]),
          ],
        ],
        own: [_reverb()],
      );

      expect(asked(track, {}), taken(track));
      expect(
        asked(track, {
          'loop:2:0': const [TakePedal('drive')],
          'track:2': const [TakePedal('reverb')],
        }),
        taken(track),
      );
    });

    test('a changed knob makes a sound with everything else as it was', () {
      final track = _track(
        lanes: [
          [
            _drive(
              switches: [(frame: 100, on: false)],
              settings: [
                (frame: 50, param: 0, value: 0.25),
                (frame: 150, param: 1, value: 0.25),
              ],
            ),
          ],
          [_drive(slot: 'other')],
        ],
        own: [_reverb()],
      );
      final board = asked(track, {
        'loop:2:0': const [
          TakePedal('drive', values: {1: 0.5}),
        ],
      });

      expect(board.knobs.pedals['drive']!.values[1]!.setting, 0.5);
      final spec = specOf(board);
      expect(spec['channel'], 2);
      expect(spec['unmuted'], isFalse);
      final [changed as Map, same as Map] = spec['lanes'] as List;
      expect(changed['lane'], 0);
      expect(changed['clean'], isFalse);
      expect(((changed['effects'] as List).single as Map)['params'], [
        0.5,
        0.5,
      ]);
      expect(same['lane'], 1);
      expect(same['clean'], isFalse);
      expect(typesIn(spec['track']), [TrackEffectType.reverb.code]);
      // The knob stands still now, and the rest of what was done stays.
      expect(spec['moves'], [
        [50, 0, 0, 0, 0.25],
        [100, 0, 0, -1, 0],
      ]);
      expect(specOf(board, unmuted: true), {...spec, 'unmuted': true});
    });

    test('leaves out the place of a track whose inputs are together', () {
      for (final isTogether in [true, false]) {
        final track = _track(
          lanes: [
            [_drive()],
            [],
          ],
          isTogether: isTogether,
        );
        final spec = specOf(asked(track, {'loop:2:0': const []}));
        expect(spec['centred'], isTogether);
      }
    });

    test('a changed knob leaves the channels of the pedal as they were', () {
      const channels = {
        'input': 'left',
        'output': 'mono',
        'placement': 0.5,
        'level': 1.0,
      };
      final board = asked(
        _track(
          own: [
            RecordedPedal(entry: {..._drive().entry, 'channels': channels}),
          ],
        ),
        {
          'track:2': const [
            TakePedal('drive', values: {1: 0.5}),
          ],
        },
      );

      final effects = (specOf(board)['track'] as Map)['effects'] as List;
      expect((effects.single as Map)['channels'], channels);
    });

    test(
      'a pedal that is moved or added goes with the others of the board',
      () {
        Object? placementOf(TakeBoard board) =>
            (((specOf(board)['track'] as Map)['effects'] as List).single
                as Map)['placement'];
        final pre = _drive(placement: FxPlacement.pre);

        // Moved on a board with both kinds, its sound rings on.
        expect(
          placementOf(
            asked(
              _track(
                lanes: [
                  [pre, _reverb()],
                ],
              ),
              {
                'loop:2:0': const [TakePedal('reverb')],
                'track:2': const [TakePedal('drive')],
              },
            ),
          ),
          isNot('pre'),
        );
        // Added to a board where all stop with the track, it stops too.
        expect(
          placementOf(
            asked(
              _track(
                lanes: [
                  [pre],
                ],
              ),
              {
                'track:2': const [TakePedal('new', look: 'Chorus')],
              },
            ),
          ),
          'pre',
        );
      },
    );

    test('leaves the recording without its pedals only when one that came with '
        'it changes', () {
      final track = _track(
        lanes: [
          [_drive(placement: FxPlacement.pre), _reverb()],
        ],
      );
      Object? cleanWith(List<TakePedal> pedals) {
        final spec = specOf(asked(track, {'loop:2:0': pedals}));
        return ((spec['lanes'] as List).single as Map)['clean'];
      }

      expect(
        cleanWith(const [TakePedal('drive'), TakePedal('reverb', on: false)]),
        isFalse,
      );
      expect(cleanWith(const [TakePedal('drive')]), isFalse);
      expect(
        cleanWith(const [TakePedal('drive', on: false), TakePedal('reverb')]),
        isTrue,
      );
      expect(cleanWith(const [TakePedal('reverb')]), isTrue);
    });

    test('a knob that sets another one does so here', () {
      // Mid Freq of the Dub Rack's EQ sets its Mid Gain.
      final track = _track(
        own: [
          RecordedPedal(
            entry: {
              ..._entry(TrackEffectType.eq, slot: 'eq'),
              'module': 'Parametric EQ',
              'variant': 'Dub Rack',
            },
            settings: const [
              (frame: 50, param: 0, value: 0.25),
              (frame: 100, param: 7, value: 0.5),
              (frame: 100, param: 15, value: 0.5),
            ],
          ),
        ],
      );
      List<double> params(Map<String, dynamic> spec) => [
        for (final param
            in (((spec['track'] as Map)['effects'] as List).single
                    as Map)['params']
                as List)
          (param as num).toDouble(),
      ];

      final one = specOf(
        asked(track, {
          'track:2': const [
            TakePedal('eq', values: {15: 0.875}),
          ],
        }),
      );
      expect((params(one)[15], params(one)[7]), (0.875, 0.875));
      expect(one['moves'], [
        [50, -1, 0, 0, 0.25],
      ]);

      final both = specOf(
        asked(track, {
          'track:2': const [
            TakePedal('eq', values: {7: 0.125, 15: 0.875}),
          ],
        }),
      );
      expect((params(both)[15], params(both)[7]), (0.875, 0.125));
    });

    test('a switched pedal is so for the whole track', () {
      final track = _track(
        own: [
          _drive(
            switches: [(frame: 100, on: false)],
            settings: [(frame: 50, param: 0, value: 0.25)],
          ),
        ],
      );
      final board = asked(track, {
        'track:2': const [TakePedal('drive', on: true)],
      });

      expect(board.presses, isEmpty);
      expect(specOf(board)['moves'], [
        [50, -1, 0, 0, 0.25],
      ]);
    });

    test('pedals are moved, added and removed', () {
      final track = _track(
        lanes: [
          [_drive(), _reverb()],
        ],
        own: [_drive(slot: 'own')],
      );
      final board = asked(track, {
        'loop:2:0': const [TakePedal('reverb')],
        'track:2': const [
          TakePedal('new', look: 'Chorus', on: false),
          TakePedal('drive'),
        ],
      });

      expect(
        [for (final p in board.board.runs.single.pedals) (p.slot, p.chain)],
        [('reverb', 'loop:2:0'), ('new', 'track:2'), ('drive', 'track:2')],
      );
      expect(board.knobs.pedals['new']!.on, isFalse);
      final spec = specOf(board);
      expect(typesIn((spec['lanes'] as List).single), [
        TrackEffectType.reverb.code,
      ]);
      expect(typesIn(spec['track']).last, TrackEffectType.drive.code);
    });

    test('a pedal that leaves its rack stands alone', () {
      RecordedPedal racked(String slot) => RecordedPedal(
        entry: _entry(TrackEffectType.drive, slot: slot, rack: 'r'),
      );
      final track = _track(
        own: [racked('a'), racked('b'), racked('c'), _reverb()],
      );
      final board = asked(track, {
        'track:2': const [
          TakePedal('b'),
          TakePedal('c'),
          TakePedal('reverb'),
          TakePedal('a'),
        ],
      });

      final effects = (specOf(board)['track'] as Map)['effects'] as List;
      expect(
        [for (final e in effects) ((e as Map)['rack'] as Map?)?['id']],
        ['r', 'r', null, null],
      );
    });

    test('the same pedals have the same names', () {
      TakeBoard board(double at) => asked(_track(own: [_drive()]), {
        'track:2': [
          TakePedal('drive', values: {0: at}),
        ],
      });

      expect(board(0.25).sound, board(0.25).sound);
      expect(board(0.25).sound, isNot(board(0.5).sound));
      final RemadeNames(:played, :unmuted) = board(0.25).sound!;
      expect(played, isNot(unmuted));
    });

    test('an older take gets the sound of its whole-track pedals', () {
      expect(taken(_track(own: [_drive()], ownLogged: false)).sound, isNotNull);
      expect(
        taken(_track(own: [_reverb(on: false)], ownLogged: false)).sound,
        isNull,
      );
      expect(
        taken(
          _track(
            lanes: [
              [_drive()],
            ],
            ownLogged: false,
          ),
        ).sound,
        isNull,
      );
    });

    test('a hosted plugin is shown and can only be moved or removed', () {
      final track = _track(
        own: [
          const RecordedPedal(
            entry: {
              'type': 8,
              'slotId': 'plugin',
              'name': 'Echo',
              'plugin': {'format': 0, 'id': 'com.example.echo'},
            },
          ),
          _drive(),
        ],
      );

      final pedal = taken(track).board.runs.single.pedals.first;
      expect((pedal.slot, pedal.plugin), ('plugin', true));
      expect(
        asked(track, {
          'track:2': const [TakePedal('drive'), TakePedal('plugin')],
        }).sound,
        isNotNull,
      );
      expect(
        () => asked(track, {
          'track:2': const [TakePedal('plugin', on: false), TakePedal('drive')],
        }),
        throwsA(isA<CompanionFormatException>()),
      );
    });

    test('refuses what makes no sense', () {
      final track = _track(own: [_drive(), _reverb()]);
      for (final chains in <Map<String, List<TakePedal>>>[
        {
          'track:3': const [TakePedal('drive')],
        },
        {
          'track:2': const [TakePedal('nobody')],
        },
        {
          'track:2': const [TakePedal('drive'), TakePedal('drive')],
        },
        // It is still on the other chain.
        {
          'loop:2:0': const [TakePedal('drive')],
        },
        {
          'track:2': const [TakePedal('new', look: 'No such pedal')],
        },
        {
          'track:2': const [
            TakePedal('drive', values: {99: 0.5}),
          ],
        },
        {
          'track:2': const [
            TakePedal('drive', values: {0: 1.5}),
          ],
        },
        {
          'track:2': [
            for (var i = 0; i < 65; i++) TakePedal('$i', look: 'Chorus'),
          ],
        },
      ]) {
        expect(
          () => asked(track, chains),
          throwsA(isA<CompanionFormatException>()),
          reason: '$chains',
        );
      }
    });

    test('forgets the sounds that were asked for longest ago', () {
      final track = _track(own: [_drive()]);
      RemadeNames ask(double at) => asked(track, {
        'track:2': [
          TakePedal('drive', values: {0: at}),
        ],
      }).sound!;

      final first = ask(0);
      final second = ask(0.01);
      for (var i = 0; i < 30; i++) {
        ask(0.1 + i / 100);
      }
      expect(boards.remakeOf('take', 'track:2', first.played), isNotNull);
      ask(0.9);
      expect(boards.remakeOf('take', 'track:2', first.played), isNotNull);
      expect(boards.remakeOf('take', 'track:2', second.played), isNull);
      expect(boards.remakeOf('other', 'track:2', first.played), isNull);
    });
  });
}
