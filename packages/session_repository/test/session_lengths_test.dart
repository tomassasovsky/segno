import 'package:flutter_test/flutter_test.dart';
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/src/session_lengths.dart';

/// The rates the devices of a session run at.
const _rates = [44100, 48000, 88200, 96000];

const _none = HistoryEntry(HistoryKind.layer);

/// A layer [length] frames long in its session, recorded as [frames] at [rate]
/// when that was another rate.
SessionLayer _layer(int length, {int? frames, int? rate}) => SessionLayer(
  file: 'L$length-$frames-$rate.wav',
  identity: SessionAudioIdentity(
    audioId: 'sha256:${'0' * 64}',
    frames: frames ?? length,
    sampleRate: rate ?? 0,
    channels: 1,
  ),
  lengthFrames: rate == null ? null : length,
);

SessionTrack _track(
  int channel,
  List<SessionLayer> layers, {
  List<HistoryEntry>? history,
  int? undo,
  int span = 0,
}) => SessionTrack(
  channel: channel,
  multiple: 1,
  lengthFrames:
      layers[undo ?? layers.length - 1].lengthFrames ??
      layers[undo ?? layers.length - 1].identity!.frames,
  fadeAmount: 1,
  reversed: false,
  spanFrames: span,
  lanes: [
    SessionLane(
      lane: 0,
      volume: 1,
      muted: false,
      outputMask: 3,
      inputChannel: 0,
      layers: layers,
      history: TrackHistory(
        history ?? [for (var i = 1; i < layers.length; i++) _none],
        undoCount: undo ?? layers.length - 1,
      ),
    ),
  ],
);

Session _session(
  int rate,
  List<SessionTrack> tracks, {
  int base = 0,
  int recorded = 0,
  LooperMode mode = LooperMode.sync,
}) => Session(
  sampleRate: rate,
  channels: 2,
  baseLengthFrames: base,
  recordedLengthFrames: recorded,
  recordedTempoBpm: recorded == 0 ? 0 : 120,
  looperMode: mode,
  tracks: tracks,
);

Session _at(Session session, int rate) => sessionAtRate(
  session,
  rate,
  recordedOf: (layer) => (
    frames: layer.identity!.frames,
    rate: layer.lengthFrames == null
        ? session.sampleRate
        : layer.identity!.sampleRate,
  ),
);

/// As [_at], with each layer saying how it was recorded as a save writes it.
Session _opened(Session session, int rate) {
  final json = _at(session, rate).toJson();
  for (final (t, track) in (json['tracks'] as List).indexed) {
    final lanes = (track as Map<String, dynamic>)['lanes'] as List;
    for (final (i, layer) in ((lanes.first as Map)['layers'] as List).indexed) {
      final was = session.tracks[t].lanes.first.layers[i];
      (layer as Map<String, dynamic>)['sampleRate'] = was.lengthFrames == null
          ? session.sampleRate
          : was.identity!.sampleRate;
    }
  }
  return Session.fromJson(json);
}

List<List<int>> _lengths(Session session) => [
  for (final track in session.tracks)
    [
      for (final layer in track.lanes.first.layers)
        layer.lengthFrames ?? layer.identity!.frames,
    ],
];

void main() {
  test('a session of the rate of the device stays as it is', () {
    final session = _session(48000, [
      _track(0, [_layer(100, frames: 92, rate: 44100)]),
    ], base: 100);
    expect(_at(session, 48000), same(session));
  });

  test('every track fits its loop at every rate, and the first lengths come '
      'back with the first rate', () {
    for (final from in _rates) {
      for (final to in _rates) {
        for (final half in [
          for (var n = 5000; n < 5100; n++) n,
          22050,
          48001,
        ]) {
          final base = half * 2;
          final session = _session(from, [
            _track(0, [_layer(base)]),
            _track(1, [_layer(half)]),
            _track(2, [_layer(base * 2), _layer(base * 2)]),
            _track(3, [_layer(base * 4)]),
          ], base: base);
          final there = _opened(session, to);
          final why = '$base frames from $from to $to';
          final at = there.baseLengthFrames;
          expect(
            (at - base * to / from).abs(),
            lessThanOrEqualTo(1),
            reason: why,
          );
          expect(_lengths(there), [
            [at],
            [at ~/ 2],
            [at * 2, at * 2],
            [at * 4],
          ], reason: why);
          expect(at.isEven, isTrue, reason: why);
          expect(
            [for (final t in there.tracks) t.lengthFrames],
            [at, at ~/ 2, at * 2, at * 4],
            reason: why,
          );
          final back = _opened(there, from);
          expect(back.baseLengthFrames, base, reason: why);
          expect(_lengths(back), _lengths(session), reason: why);
        }
      }
    }
  });

  test('a loop without a half track can have an odd length', () {
    final session = _session(44100, [
      _track(0, [_layer(10001)]),
      _track(1, [_layer(20002)]),
    ], base: 10001);
    final there = _opened(session, 96000);
    expect(there.baseLengthFrames, (10001 * 96000 / 44100).round());
    expect(_lengths(there), [
      [there.baseLengthFrames],
      [there.baseLengthFrames * 2],
    ]);
    expect(there.sampleRate, 96000);
  });

  test('a layer recorded at the rate of the device needs no length of its '
      'own', () {
    final session = _session(96000, [
      _track(0, [_layer(21771, frames: 10001, rate: 44100), _layer(21771)]),
    ], base: 21771);
    final layers = _opened(session, 44100).tracks.single.lanes.single.layers;
    expect(layers.first.lengthFrames, isNull);
    expect(layers.last.lengthFrames, 10001);
  });

  test('a take from another tempo keeps its laps of its own loop, and the '
      'loop after the change keeps its length', () {
    final session = _session(
      44100,
      [
        _track(0, [_layer(10001)]),
        _track(1, [_layer(18006)], span: 9003),
        _track(2, [_layer(4003)], span: 8006),
      ],
      base: 9003,
      recorded: 10001,
    );
    final there = _opened(session, 96000);
    final [_, whole, half] = there.tracks;
    expect(there.recordedLengthFrames, (10001 * 96000 / 44100).round());
    expect(_lengths(there)[0], [there.recordedLengthFrames]);
    expect(whole.spanFrames, (9003 * 96000 / 44100).round());
    // The span and the loop after the change were as long as each other.
    expect(there.baseLengthFrames, whole.spanFrames);
    expect(_lengths(there)[1], [whole.spanFrames * 2]);
    expect(_lengths(there)[2], [half.spanFrames ~/ 2]);
    expect(half.spanFrames.isEven, isTrue);
  });

  for (final mode in [LooperMode.free, LooperMode.song]) {
    test('${mode.name}: every track is its own loop', () {
      final session = _session(48000, [
        _track(0, [_layer(10001)]),
        _track(1, [_layer(7003)]),
        _track(2, [_layer(10001)]),
      ], mode: mode);
      final there = _opened(session, 44100);
      expect(there.baseLengthFrames, 0);
      expect(_lengths(there), [
        [(10001 * .91875).round()],
        [(7003 * .91875).round()],
        [(10001 * .91875).round()],
      ]);
    });
  }

  test('the steps of a length edit keep their share of the loop, and where '
      'the playhead goes', () {
    final session = _session(
      44100,
      [
        _track(
          0,
          [_layer(20002), _layer(10001), _layer(3333)],
          undo: 1,
          history: const [
            HistoryEntry(HistoryKind.length, start: -10001),
            HistoryEntry(HistoryKind.length, start: 3333),
          ],
        ),
      ],
      base: 10001,
      mode: LooperMode.multi,
    );
    final there = _opened(session, 96000);
    final at = there.baseLengthFrames;
    final cut = (3333 * 96000 / 44100).round();
    expect(_lengths(there), [
      [at * 2, at, cut],
    ]);
    expect(
      [
        for (final e in there.tracks.single.lanes.single.history.entries)
          e.start,
      ],
      [-at, cut],
    );
    expect(_lengths(_opened(there, 44100)), [
      [20002, 10001, 3333],
    ]);
  });

  test('a loop as long as can be still fits at the other rate', () {
    for (final from in _rates) {
      for (final to in _rates) {
        // Four loops, the longest of them as long as the engine takes.
        final base = 600 * from ~/ 4 - 1;
        final there = _opened(
          _session(from, [
            _track(0, [_layer(base)]),
            _track(1, [_layer(base * 4)]),
          ], base: base),
          to,
        );
        expect(_lengths(there).last.single, lessThanOrEqualTo(600 * to));
        expect(_lengths(there).last.single, there.baseLengthFrames * 4);
      }
    }
  });

  test(
    'beside a half track, a step of another length than any number of halves '
    'can be as long as the longest loop',
    () {
      const pressed = 310 * 44100 + 7;
      final session = _session(44100, [
        _track(
          0,
          [_layer(pressed), _layer(310 * 44100)],
          history: const [HistoryEntry(HistoryKind.length, start: pressed - 1)],
        ),
        _track(1, [_layer(155 * 44100)]),
      ], base: 310 * 44100);
      final there = _opened(session, 48000);
      expect(_lengths(there), [
        [(pressed * 48000 / 44100).round(), 310 * 48000],
        [155 * 48000],
      ]);
      expect(
        there.tracks.first.lanes.single.history.entries.single.start,
        ((pressed - 1) * 48000 / 44100).round(),
      );
    },
  );

  test('a loop that was halved goes back to twice its length, less the frames '
      'the half was rounded by', () {
    for (final from in _rates) {
      for (final to in _rates) {
        for (var long = 95990; long < 95999; long++) {
          final half = (long + 1) ~/ 2;
          final quarter = (half + 1) ~/ 2;
          final there = _opened(
            _session(from, [
              _track(
                0,
                [_layer(long), _layer(half), _layer(quarter)],
                history: const [
                  HistoryEntry(HistoryKind.length),
                  HistoryEntry(HistoryKind.length),
                ],
              ),
            ], base: quarter),
            to,
          );
          final at = there.baseLengthFrames;
          final why = '$long frames from $from to $to';
          expect(
            (at - quarter * to / from).abs(),
            lessThanOrEqualTo(1),
            reason: why,
          );
          expect(_lengths(there).single, [
            at * 4 - (quarter * 4 - long),
            at * 2 - (quarter * 2 - half),
            at,
          ], reason: why);
        }
      }
    }
  });

  test('a loop with the half of it to redo halves to that again', () {
    final there = _opened(
      _session(44100, [
        _track(
          0,
          [_layer(95999), _layer(48000), _layer(24000)],
          undo: 0,
          history: const [
            HistoryEntry(HistoryKind.length),
            HistoryEntry(HistoryKind.length),
          ],
        ),
      ], base: 95999),
      48000,
    );
    final [loop, half, quarter] = _lengths(there).single;
    expect(loop, (95999 * 48000 / 44100).round());
    expect(half, (loop + 1) ~/ 2);
    expect(quarter, (half + 1) ~/ 2);
  });

  test('every step stays twice or half of the one beside it, and the first '
      'lengths come back', () {
    for (final from in _rates) {
      for (final to in _rates) {
        for (var long = 95990; long < 96000; long++) {
          final half = (long + 1) ~/ 2;
          final quarter = (half + 1) ~/ 2;
          // Halved twice, then doubled three times.
          final lengths = [long, half, quarter];
          for (var n = 1; n <= 3; n++) {
            lengths.add(quarter << n);
          }
          for (var live = 0; live < lengths.length; live++) {
            final session = _session(from, [
              _track(
                0,
                [for (final length in lengths) _layer(length)],
                undo: live,
                history: [
                  for (var n = 1; n < lengths.length; n++)
                    const HistoryEntry(HistoryKind.length),
                ],
              ),
            ], base: lengths[live]);
            final there = _opened(session, to);
            final why = '$long frames, $live playing, from $from to $to';
            final at = _lengths(there).single;
            expect(there.baseLengthFrames, at[live], reason: why);
            expect(
              (at[live] - lengths[live] * to / from).abs(),
              lessThanOrEqualTo(4),
              reason: why,
            );
            expect(at[1], (at[0] + 1) ~/ 2, reason: why);
            expect(at[2], (at[1] + 1) ~/ 2, reason: why);
            for (var n = 3; n < at.length; n++) {
              // Undone to, a doubled loop is the half, rounded up.
              expect(at[n - 1], (at[n] + 1) ~/ 2, reason: why);
            }
            expect(_lengths(_opened(there, from)).single, lengths, reason: why);
          }
        }
      }
    }
  });

  test('the first lengths come back also after several other rates', () {
    for (final (:first, :others) in [
      (first: 96000, others: [48000, 88200]),
      (first: 88200, others: [44100, 96000]),
      (first: 192000, others: [48000, 88200, 44100]),
    ]) {
      for (var half = 133300; half < 133400; half++) {
        final session = _session(first, [
          _track(0, [_layer(half * 2)]),
          _track(1, [_layer(half)]),
          _track(2, [_layer(half * 8)]),
        ], base: half * 2);
        final back = [...others, first].fold(session, _opened);
        final why = '$half at $first, by way of $others';
        expect(back.baseLengthFrames, half * 2, reason: why);
        expect(_lengths(back), _lengths(session), reason: why);
        expect(
          [
            for (final track in back.tracks)
              track.lanes.single.layers.single.lengthFrames,
          ],
          [null, null, null],
          reason: why,
        );
      }
    }
  });

  test('a loop doubled up to the longest there is still fits at the other '
      'rate', () {
    final there = _opened(
      _session(48000, [
        _track(
          0,
          [for (var n = 0; n <= 6; n++) _layer(450000 << n)],
          history: [
            for (var n = 0; n < 6; n++) const HistoryEntry(HistoryKind.length),
          ],
        ),
      ], mode: LooperMode.free),
      44100,
    );
    final lengths = _lengths(there).single;
    expect(lengths.last, lessThanOrEqualTo(600 * 44100));
    for (var n = 2; n <= 6; n++) {
      expect(lengths[n], lengths[n - 1] * 2);
    }
  });

  test('a loop as long as its device takes, halved again and again, is no '
      'longer than another takes', () {
    for (final from in _rates) {
      for (final to in _rates) {
        for (final minutes in [1, 2, 10]) {
          for (var short = 0; short < 4; short++) {
            final lengths = [minutes * 60 * from - short];
            for (var n = 1; n <= 8; n++) {
              lengths.add((lengths.last + 1) ~/ 2);
              for (var live = 0; live < lengths.length; live++) {
                final there = _opened(
                  _session(from, [
                    _track(
                      0,
                      [for (final length in lengths) _layer(length)],
                      undo: live,
                      history: [
                        for (var i = 1; i < lengths.length; i++)
                          const HistoryEntry(HistoryKind.length),
                      ],
                    ),
                  ], base: lengths[live]),
                  to,
                );
                final why = '$lengths, $live playing, from $from to $to';
                final at = _lengths(there).single;
                expect(
                  at[0],
                  lessThanOrEqualTo(minutes * 60 * to),
                  reason: why,
                );
                expect(there.baseLengthFrames, at[live], reason: why);
                expect(
                  (at[live] - lengths[live] * to / from).abs(),
                  lessThanOrEqualTo(2),
                  reason: why,
                );
                for (var i = 1; i < at.length; i++) {
                  expect(at[i], (at[i - 1] + 1) ~/ 2, reason: why);
                }
              }
            }
          }
        }
      }
    }
  });

  test('a loop that was halved and doubled is no longer than a device '
      'takes', () {
    for (final from in _rates) {
      for (final to in [..._rates, 192000]) {
        for (final minutes in [1, 10]) {
          for (var halved = 1; halved <= 8; halved++) {
            for (var doubled = 1; doubled <= halved; doubled++) {
              final lengths = [minutes * 60 * from];
              for (var n = 0; n < halved; n++) {
                lengths.add((lengths.last + 1) ~/ 2);
              }
              for (var n = 0; n < doubled; n++) {
                lengths.add(lengths.last * 2);
              }
              if (lengths.last > lengths.first) continue;
              final live = lengths.length - 1;
              final there = _opened(
                _session(from, [
                  _track(
                    0,
                    [for (final length in lengths) _layer(length)],
                    history: [
                      for (var i = 0; i < live; i++)
                        const HistoryEntry(HistoryKind.length),
                    ],
                  ),
                ], base: lengths.last),
                to,
              );
              final why = '$lengths from $from to $to';
              final at = _lengths(there).single;
              expect(at[0], lessThanOrEqualTo(minutes * 60 * to), reason: why);
              expect(there.baseLengthFrames, at[live], reason: why);
              expect(
                (at[live] - lengths[live] * to / from).abs() * 1000,
                lessThanOrEqualTo(at[live]),
                reason: why,
              );
              for (var i = 1; i <= live; i++) {
                final (long, half) = i <= halved
                    ? (at[i - 1], at[i])
                    : (at[i], at[i - 1]);
                expect(half, (long + 1) ~/ 2, reason: why);
              }
            }
          }
        }
      }
    }
  });

  test('a loop halved from the longest there is comes back as it was', () {
    const lengths = [2646000, 1323000, 661500, 330750, 165375, 82688];
    final session = _session(44100, [
      _track(
        0,
        [for (final length in lengths) _layer(length)],
        history: [
          for (var i = 1; i < lengths.length; i++)
            const HistoryEntry(HistoryKind.length),
        ],
      ),
    ], base: lengths.last);
    final back = _opened(_opened(session, 48000), 44100);
    expect(_lengths(back).single, lengths);
  });

  test('a loop keeps its length beside a step too long that does not hang on '
      'it', () {
    const lengths = [2646000, 1323000, 661500, 330750, 165375, 82688, 82000];
    final there = _opened(
      _session(44100, [
        _track(
          0,
          [for (final length in lengths) _layer(length)],
          history: [
            for (var i = 1; i < lengths.length; i++)
              const HistoryEntry(HistoryKind.length),
          ],
        ),
      ], base: lengths.last),
      48000,
    );
    expect(there.baseLengthFrames, (82000 * 48000 / 44100).round());
  });

  test('every track still fits a loop that gave way to a longer step', () {
    const lengths = [
      2880000, 1440000, 720000, 360000, 180000, 90000, 180000, 360000, //
    ];
    final there = _opened(
      _session(48000, [
        _track(
          0,
          [for (final length in lengths) _layer(length)],
          history: [
            for (var i = 1; i < lengths.length; i++)
              const HistoryEntry(HistoryKind.length),
          ],
        ),
        _track(1, [_layer(720000)]),
        _track(2, [_layer(1440000)]),
      ], base: 360000),
      44100,
    );
    final base = there.baseLengthFrames;
    expect(base, lessThan(360000 * 44100 ~/ 48000));
    expect(_lengths(there).first.first, lessThanOrEqualTo(2646000));
    expect(_lengths(there).first.last, base);
    expect(_lengths(there)[1].single, base * 2);
    expect(_lengths(there)[2].single, base * 4);
  });

  test('a loop keeps at least one frame', () {
    final session = _session(96000, [
      _track(0, [_layer(1)]),
    ], base: 1);
    expect(_opened(session, 44100).baseLengthFrames, 1);
  });
}
