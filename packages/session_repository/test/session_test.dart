import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:session_repository/session_repository.dart';

const Map<String, dynamic> _inner = {
  'device': 'Drift',
  'preset': 'Inner',
  'values': <String, dynamic>{},
};

void main() {
  const session = Session(
    sampleRate: 48000,
    channels: 1,
    baseLengthFrames: 96000,
    tracks: [
      SessionTrack(
        fadeAmount: 1,
        reversed: false,
        channel: 0,
        multiple: 1,
        lengthFrames: 96000,
        lanes: [
          SessionLane(
            lane: 0,
            volume: 0.8,
            muted: false,
            outputMask: 0x3,
            inputChannel: 0,
            layers: [SessionLayer(file: 'track0_lane0_L0.wav')],
            history: TrackHistory.none,
          ),
          SessionLane(
            lane: 1,
            volume: 0.6,
            muted: true,
            outputMask: 0x2,
            inputChannel: 1,
            layers: [SessionLayer(file: 'track0_lane1_L0.wav')],
            history: TrackHistory.none,
          ),
        ],
      ),
      SessionTrack(
        fadeAmount: 1,
        reversed: false,
        channel: 1,
        multiple: 2,
        lengthFrames: 192000,
        lanes: [
          SessionLane(
            lane: 0,
            volume: 0.5,
            muted: true,
            outputMask: 0x3,
            inputChannel: 0,
            layers: [SessionLayer(file: 'track1_lane0_L0.wav')],
            history: TrackHistory.none,
          ),
        ],
      ),
    ],
    laneChains: [
      SessionLaneChain(channel: 0, lane: 0, encoded: '[{"t":1}]'),
      SessionLaneChain(channel: 1, lane: 0, encoded: '[{"t":7}]'),
    ],
    monitors: [
      SessionMonitor(
        input: 0,
        mode: 'on',
        outputMask: 0x3,
        volume: 0.9,
        muted: false,
        encoded: '[{"t":2}]',
      ),
    ],
    // The two bus stages (schema v5). Their strings are opaque here, exactly
    // like the lane/monitor ones above — a chain-envelope shape stands in for
    // the real `encodeFxChain` output the app-side mapper produces.
    trackChains: [
      SessionTrackChain(
        channel: 0,
        encoded: '{"chainEnabled":false,"entries":[{"t":3}]}',
      ),
      SessionTrackChain(
        channel: 1,
        encoded: '{"chainEnabled":true,"entries":[]}',
      ),
    ],
    outputChains: [
      SessionOutputChain(
        bus: 0,
        encoded: '{"chainEnabled":true,"entries":[{"t":9}]}',
      ),
    ],
    tempoBpm: 128.5,
    tempoSource: TempoSource.manual,
    tsNum: 6,
    tsDen: 8,
    quantizeDiv: GridDivision.eighth,
    loopBars: 5,
    recordTiming: RecordTiming.eighth,
    overdubDecay: 25,
    clickMode: ClickMode.rec,
    clickOutputMask: 0x3,
    clickVolume: 0.75,
    countInBars: 2,
    looperMode: LooperMode.band,
    primaryTrack: 1,
    rhythmTracks: {2, 1},
    defaultOneShot: true,
    defaultLengthPresetBars: 8,
    trackOneShotOverrides: {0: true, 2: false},
    trackRecordTimingOverrides: {0: RecordTiming.bar, 2: RecordTiming.eighth},
    trackOverdubDecayOverrides: {0: 30, 2: 25},
    trackLengthPresetOverrides: {0: 4, 2: 8},
    syncTempo: false,
    recDub: true,
    autoRecord: true,
  );

  group('SessionTrack Fade amount', () {
    test('strictly preserves stationary endpoints and value identity', () {
      final original = session.tracks.first;
      for (final amount in [0.0, .25, 1.0]) {
        final json = {...original.toJson(), 'fadeAmount': amount};
        final decoded = SessionTrack.fromJson(json);
        expect(decoded.fadeAmount, amount);
        expect(decoded.toJson()['fadeAmount'], amount);
        expect(SessionTrack.fromJson(decoded.toJson()), decoded);
        expect(
          SessionTrack.fromJson(decoded.toJson()).hashCode,
          decoded.hashCode,
        );
        if (amount != original.fadeAmount) {
          expect(decoded, isNot(original));
        }
      }
    });
    test(
      'rejects missing and malformed amounts rather than assuming unity',
      () {
        final json = session.tracks.first.toJson()..remove('fadeAmount');
        expect(() => SessionTrack.fromJson(json), throwsFormatException);
        for (final invalid in [
          null,
          '0.5',
          true,
          -.1,
          1.1,
          double.nan,
          double.infinity,
          double.negativeInfinity,
        ]) {
          expect(
            () => SessionTrack.fromJson({...json, 'fadeAmount': invalid}),
            throwsFormatException,
          );
        }
      },
    );
  });

  group('SessionTrack playback direction', () {
    test('round-trips and takes part in value identity', () {
      final original = session.tracks.first;
      final json = {...original.toJson(), 'reversed': true};
      final decoded = SessionTrack.fromJson(json);
      expect(decoded.reversed, isTrue);
      expect(decoded.toJson()['reversed'], isTrue);
      expect(SessionTrack.fromJson(decoded.toJson()), decoded);
      expect(decoded, isNot(original));
      expect(decoded.hashCode, isNot(original.hashCode));
    });

    test('rejects a missing or malformed direction rather than assuming '
        'forward', () {
      final json = session.tracks.first.toJson()..remove('reversed');
      expect(() => SessionTrack.fromJson(json), throwsFormatException);
      for (final invalid in [null, 0, 1, 'true', 'reversed']) {
        expect(
          () => SessionTrack.fromJson({...json, 'reversed': invalid}),
          throwsFormatException,
        );
      }
    });

    test('direction is carried since version 13', () {
      expect(Session.formatVersion, greaterThanOrEqualTo(13));
      final json = session.toJson()..['version'] = 11;
      expect(
        () => Session.fromJson(json),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
    });
  });

  group('Speed and Transpose (#1179, schema 26)', () {
    const transformed = Session(
      sampleRate: 48000,
      channels: 1,
      baseLengthFrames: 4,
      speed: SpeedFactor.half,
      transposeBypass: true,
      loopQuantizeBypass: true,
      tracks: [
        SessionTrack(
          channel: 0,
          multiple: 1,
          lengthFrames: 4,
          fadeAmount: 1,
          reversed: false,
          transposeSemitones: -12,
          lanes: [],
        ),
      ],
    );

    test('round-trip', () {
      final json = jsonDecode(jsonEncode(transformed.toJson()));
      final back = Session.fromJson(json as Map<String, dynamic>);
      expect(back, transformed);
      expect(back.hashCode, transformed.hashCode);
      expect(json['speed'], 'half');
      expect(back.speed, SpeedFactor.half);
      expect(back.transposeBypass, isTrue);
      expect(back.loopQuantizeBypass, isTrue);
      expect(back.tracks.single.transposeSemitones, -12);
    });

    test('refuse malformed values at decode, field by field', () {
      final good = transformed.toJson();
      for (final (key, bad) in <(String, Object?)>[
        ('speed', null),
        ('speed', 'third'),
        ('speed', 0.5),
        ('transposeBypass', null),
        ('transposeBypass', 'on'),
        ('loopQuantizeBypass', null),
        ('loopQuantizeBypass', 'on'),
      ]) {
        expect(
          () => Session.fromJson({...good, key: bad}),
          throwsA(anyOf(isA<FormatException>(), isA<TypeError>())),
          reason: '$key: $bad',
        );
      }
      final track = (good['tracks'] as List).single as Map<String, dynamic>;
      for (final bad in <Object?>[null, 13, -13, 1.5, '2']) {
        expect(
          () => Session.fromJson({
            ...good,
            'tracks': [
              {...track, 'transposeSemitones': bad},
            ],
          }),
          throwsFormatException,
          reason: 'transposeSemitones: $bad',
        );
      }
    });
  });

  group('Audio & tempo (#1179, schema 14)', () {
    const retimed = Session(
      sampleRate: 48000,
      channels: 1,
      baseLengthFrames: 2400,
      tempoBpm: 100,
      tempoSource: TempoSource.manual,
      loopBars: 1,
      recordedTempoBpm: 120,
      recordedLengthFrames: 2000,
      defaultFollowTempo: false,
      trackFollowTempoOverrides: {1: true, 3: false},
      defaultPitchMode: PitchMode.followsSpeed,
      trackPitchModeOverrides: {2: PitchMode.unchanged},
      defaultLoopQuantize: LoopQuantize(LoopQuantizeNote.sixteenth),
      trackLoopQuantizeOverrides: {
        1: LoopQuantize(LoopQuantizeNote.eighthTriplet, amount: 55),
        2: LoopQuantize.off,
      },
      tracks: [
        SessionTrack(
          channel: 0,
          multiple: 1,
          lengthFrames: 2400,
          fadeAmount: 1,
          reversed: false,
          spanFrames: 2400,
          lanes: [
            SessionLane(
              lane: 0,
              volume: 1,
              muted: false,
              outputMask: 3,
              inputChannel: 0,
              layers: [SessionLayer(file: 'track0_lane0_L0.wav')],
              history: TrackHistory.none,
            ),
          ],
        ),
      ],
    );

    test('round-trips the recorded pair, spans and every setting', () {
      final json = jsonDecode(jsonEncode(retimed.toJson()));
      final back = Session.fromJson(json as Map<String, dynamic>);
      expect(back, retimed);
      expect(back.recordedTempoBpm, 120);
      expect(back.recordedLengthFrames, 2000);
      expect(back.tracks.single.spanFrames, 2400);
      expect(back.defaultFollowTempo, isFalse);
      expect(back.trackFollowTempoOverrides, {1: true, 3: false});
      expect(back.defaultPitchMode, PitchMode.followsSpeed);
      expect(back.trackPitchModeOverrides, {2: PitchMode.unchanged});
      expect(
        back.defaultLoopQuantize,
        const LoopQuantize(LoopQuantizeNote.sixteenth),
      );
      expect(back.trackLoopQuantizeOverrides, {
        1: const LoopQuantize(LoopQuantizeNote.eighthTriplet, amount: 55),
        2: LoopQuantize.off,
      });
      expect(back.hashCode, retimed.hashCode);
    });

    test('defaults: Follow on, Pitch unchanged, Quantize off, no '
        'recorded pair', () {
      const plain = Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 0,
        tracks: [],
      );
      final json = plain.toJson();
      expect(json['defaultFollowTempo'], isTrue);
      expect(json['defaultPitchMode'], 'unchanged');
      expect(json['defaultLoopQuantize'], {'note': 'off', 'amount': 100});
      expect(json['recordedTempoBpm'], 0);
      expect(json['recordedLengthFrames'], 0);
      expect(Session.fromJson(json), plain);
    });

    test('refuses malformed values at decode, field by field', () {
      final good = retimed.toJson();
      Map<String, dynamic> withTrack(Object? span) => {
        ...good,
        'tracks': [
          {...(good['tracks'] as List).single as Map<String, dynamic>}
            ..['spanFrames'] = span,
        ],
      };
      for (final (key, bad) in <(String, Object?)>[
        ('recordedTempoBpm', null),
        ('recordedTempoBpm', 25),
        ('recordedTempoBpm', 301),
        ('recordedTempoBpm', double.nan),
        ('recordedTempoBpm', 0), // a length without a tempo
        ('recordedLengthFrames', null),
        ('recordedLengthFrames', -1),
        ('recordedLengthFrames', 0), // a tempo without a length
        ('recordedLengthFrames', 2000.5),
        ('defaultFollowTempo', null),
        ('defaultFollowTempo', 'on'),
        ('trackFollowTempoOverrides', null),
        ('trackFollowTempoOverrides', {'8': true}),
        ('trackFollowTempoOverrides', {'1': 'yes'}),
        ('defaultPitchMode', null),
        ('defaultPitchMode', 'sideways'),
        ('trackPitchModeOverrides', null),
        ('trackPitchModeOverrides', {'-1': 'unchanged'}),
        ('trackPitchModeOverrides', {'1': 'sideways'}),
        ('defaultLoopQuantize', null),
        ('defaultLoopQuantize', 'eighth'),
        ('defaultLoopQuantize', {'note': 'eighth'}),
        ('defaultLoopQuantize', {'note': 'fifth', 'amount': 100}),
        ('defaultLoopQuantize', {'note': 'eighth', 'amount': 101}),
        ('defaultLoopQuantize', {'note': 'eighth', 'amount': -1}),
        ('trackLoopQuantizeOverrides', null),
        (
          'trackLoopQuantizeOverrides',
          {
            '8': {'note': 'eighth', 'amount': 100},
          },
        ),
        ('trackLoopQuantizeOverrides', {'1': 'eighth'}),
        ('trackMonitorThrough', null),
        ('trackMonitorThrough', {'8': 'armed'}),
        ('trackMonitorThrough', {'1': 'sideways'}),
      ]) {
        expect(
          () => Session.fromJson({...good, key: bad}),
          throwsA(anyOf(isA<FormatException>(), isA<TypeError>())),
          reason: '$key: $bad',
        );
      }
      for (final bad in <Object?>[null, -1, 1.5, '0']) {
        expect(
          () => Session.fromJson(withTrack(bad)),
          throwsFormatException,
          reason: 'spanFrames: $bad',
        );
      }
      expect(Session.fromJson(withTrack(0)).tracks.single.spanFrames, 0);
    });
  });

  group('the lap each take was played on (schema 17, #854)', () {
    SessionTrack track({required int multiple, int anchorLap = 0}) =>
        SessionTrack(
          channel: 1,
          multiple: multiple,
          lengthFrames: multiple * 2400,
          fadeAmount: 1,
          reversed: false,
          anchorLap: anchorLap,
          lanes: const [
            SessionLane(
              lane: 0,
              volume: 1,
              muted: false,
              outputMask: 3,
              inputChannel: 0,
              layers: [SessionLayer(file: 'track1_lane0_L0.wav')],
              history: TrackHistory.none,
            ),
          ],
        );

    test('round-trips', () {
      final played = track(multiple: 4, anchorLap: 2);
      final json = jsonDecode(jsonEncode(played.toJson()));
      final back = SessionTrack.fromJson(json as Map<String, dynamic>);
      expect(back, played);
      expect(back.anchorLap, 2);
      expect(back.hashCode, played.hashCode);
      expect(back, isNot(track(multiple: 4, anchorLap: 1)));
    });

    test('refuses a lap outside the take, or none', () {
      final good = track(multiple: 4).toJson();
      for (final bad in <Object?>[null, -1, 4, 1.5, '1']) {
        expect(
          () => SessionTrack.fromJson({...good, 'anchorLap': bad}),
          throwsFormatException,
          reason: 'anchorLap: $bad',
        );
      }
      // A take of one base loop, or a Sync division, plays from lap 0.
      expect(
        () => SessionTrack.fromJson({
          ...track(multiple: 1).toJson(),
          'anchorLap': 1,
        }),
        throwsFormatException,
      );
      expect(SessionTrack.fromJson({...good, 'anchorLap': 3}).anchorLap, 3);
    });
  });

  group('Session', () {
    test('round-trips through JSON (including jsonEncode/decode)', () {
      final json = jsonDecode(jsonEncode(session.toJson()));
      expect(Session.fromJson(json as Map<String, dynamic>), session);
    });

    test('refuses an unsupported count-in at decode', () {
      for (final bad in <Object?>[3, 5, -1, 1.5, '2', null]) {
        expect(
          () => Session.fromJson({...session.toJson(), 'countInBars': bad}),
          throwsFormatException,
          reason: '$bad',
        );
      }
      for (final good in [0, 1, 2, 4]) {
        expect(
          Session.fromJson({...session.toJson(), 'countInBars': good})
              .countInBars,
          good,
        );
      }
    });

    for (final key in [
      'trackRecordTimingOverrides',
      'trackOverdubDecayOverrides',
      'trackOneShotOverrides',
      'trackLengthPresetOverrides',
      'trackPans',
    ]) {
      test('refuses a $key key outside the eight tracks at decode', () {
        final valid = session.toJson()[key] as Map<String, dynamic>? ?? {};
        final value = switch (key) {
          'trackRecordTimingOverrides' => 'bar',
          'trackOneShotOverrides' => true,
          'trackPans' => 0.5,
          _ => 4,
        };
        for (final bad in ['8', '-1']) {
          expect(
            () => Session.fromJson({
              ...session.toJson(),
              key: {...valid, bad: value},
            }),
            throwsFormatException,
            reason: bad,
          );
        }
        expect(
          () => Session.fromJson({
            ...session.toJson(),
            key: {...valid, '7': value},
          }),
          returnsNormally,
        );
      });
    }

    test(
      'Fade duration equality distinguishes Default and Custom membership',
      () {
        final base = session.toJson();
        final changedDefault = Session.fromJson({
          ...base,
          'defaultFadeDurationMs': 8000,
        });
        final explicitDefault = Session.fromJson({
          ...base,
          'trackFadeDurationOverrides': const {'0': 4000},
        });
        expect(changedDefault, isNot(session));
        expect(explicitDefault, isNot(session));
        expect({session, changedDefault, explicitDefault}, hasLength(3));
        final forward = Session.fromJson({
          ...base,
          'trackFadeDurationOverrides': const {'0': 4000, '7': 8000},
        });
        final reversed = Session.fromJson({
          ...base,
          'trackFadeDurationOverrides': const {'7': 8000, '0': 4000},
        });
        expect(forward, reversed);
        expect(forward.hashCode, reversed.hashCode);
        expect({forward, reversed}, hasLength(1));
      },
    );

    test('Fade times in loop passes keep the six times and their tracks', () {
      final json = session.toJson()
        ..['defaultFadePasses'] = 0.25
        ..['trackFadePassOverrides'] = {'0': 1, '7': 8.0};
      final decoded = Session.fromJson(json);
      expect(decoded.defaultFadePasses, 0.25);
      expect(decoded.trackFadePassOverrides, {0: 1.0, 7: 8.0});
      expect(Session.fromJson(decoded.toJson()), decoded);
      expect(decoded, isNot(session));
      for (final invalid in [0, 0.3, 3, 16, '1', null]) {
        expect(
          () => Session.fromJson({...json, 'defaultFadePasses': invalid}),
          throwsFormatException,
        );
        expect(
          () => Session.fromJson({
            ...json,
            'trackFadePassOverrides': {'0': invalid},
          }),
          throwsFormatException,
        );
      }
    });

    test('requires exact Fade fields and preserves Custom membership', () {
      final json = session.toJson()
        ..['defaultFadeDurationMs'] = 8000
        ..['trackFadeDurationOverrides'] = {'0': 8000, '7': 500};
      final decoded = Session.fromJson(json);
      expect(decoded.defaultFadeDurationMs, 8000);
      expect(decoded.trackFadeDurationOverrides, {0: 8000, 7: 500});
      expect(
        Session.fromJson(decoded.toJson()).trackFadeDurationOverrides,
        decoded.trackFadeDurationOverrides,
      );
      for (final field in [
        'defaultFadeDurationMs',
        'trackFadeDurationOverrides',
      ]) {
        expect(
          () => Session.fromJson({...json}..remove(field)),
          throwsFormatException,
        );
      }
      for (final invalid in [0, 499, 501, 30001, 500.0, '500']) {
        expect(
          () => Session.fromJson({...json, 'defaultFadeDurationMs': invalid}),
          throwsFormatException,
        );
        expect(
          () => Session.fromJson({
            ...json,
            'trackFadeDurationOverrides': {'0': invalid},
          }),
          throwsFormatException,
        );
      }
      for (final key in ['8', '-1', '00']) {
        expect(
          () => Session.fromJson({
            ...json,
            'trackFadeDurationOverrides': {key: 500},
          }),
          throwsFormatException,
        );
      }
      expect(
        () => Session.fromJson({...json, 'version': 11}),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
    });

    test('serializes the manifest version (v34) and the grid in beats', () {
      final json = session.toJson();
      expect(json['version'], Session.formatVersion);
      expect(json['version'], 34);
      // Constructed with bars only, the beats are the bars' (#1168).
      expect(json['loopBeats'], session.loopBars * session.tsNum);
      expect(json['baseLengthFrames'], 96000);
    });

    group('backing (schema 15, #1200)', () {
      const a = SessionBackingItem(
        digest:
            'sha256:00112233445566778899aabbccddeeff'
            '00112233445566778899aabbccddeeff',
        name: 'Evening lights.wav',
      );
      const b = SessionBackingItem(
        digest:
            'sha256:ffeeddccbbaa99887766554433221100'
            'ffeeddccbbaa99887766554433221100',
        name: 'Count-in.mp3',
      );
      const backing = SessionBacking(
        prepared: [a, b],
        loaded: b,
        endMode: BackingEnd.next,
        level: 0.5,
        pan: -0.25,
        outputMask: 0xC,
      );
      final withBacking = Session.fromJson({
        ...session.toJson(),
        'backing': backing.toJson(),
        'clickPan': 0.75,
      });

      test('round-trips every field, a loaded item outside the list too', () {
        expect(withBacking.backing, backing);
        expect(withBacking.clickPan, 0.75);
        const outside = SessionBacking(prepared: [a], loaded: b);
        expect(
          Session.fromJson({
            ...session.toJson(),
            'backing': jsonDecode(jsonEncode(outside.toJson())),
          }).backing,
          outside,
        );
        expect(
          Session.fromJson(
            jsonDecode(jsonEncode(withBacking.toJson()))
                as Map<String, dynamic>,
          ),
          withBacking,
        );
      });

      test('the default is an empty, silent backing and a centred click', () {
        final json = session.toJson();
        expect(json['backing'], {
          'prepared': <Object>[],
          'loaded': null,
          'endMode': 'stop',
          'level': 1.0,
          'pan': 0.0,
          'outputMask': 0,
        });
        expect(json['clickPan'], 0.0);
      });

      test('the current schema refuses a missing backing or click pan', () {
        final json = withBacking.toJson()..remove('backing');
        expect(() => Session.fromJson(json), throwsFormatException);
        final noPan = withBacking.toJson()..remove('clickPan');
        expect(() => Session.fromJson(noPan), throwsFormatException);
      });

      test('refuses malformed items and values', () {
        Map<String, dynamic> with_(Map<String, dynamic> edit) => {
          ...withBacking.toJson(),
          'backing': {...backing.toJson(), ...edit},
        };
        for (final bad in <Map<String, dynamic>>[
          {
            'prepared': [
              {'digest': 'sha256:1234', 'name': 'x.wav'},
            ],
          },
          {
            'prepared': [
              {'digest': a.digest.toUpperCase(), 'name': 'x.wav'},
            ],
          },
          {
            'prepared': [
              {'digest': a.digest, 'name': ' '},
            ],
          },
          {
            'prepared': [
              {'digest': a.digest, 'name': 'x.wav', 'extra': 1},
            ],
          },
          {
            'prepared': [a.toJson(), a.toJson()],
          },
          {'loaded': 'sha256:00'},
          {'endMode': 'shuffle'},
          {'level': 2.5},
          {'level': -0.1},
          {'pan': 1.5},
          {'outputMask': -1},
          {'outputMask': 0.5},
          {'surprise': true},
        ]) {
          expect(
            () => Session.fromJson(with_(bad)),
            throwsFormatException,
            reason: '$bad',
          );
        }
        for (final pan in <Object>[1.01, -2, 'centre']) {
          expect(
            () => Session.fromJson({...withBacking.toJson(), 'clickPan': pan}),
            throwsFormatException,
            reason: '$pan',
          );
        }
      });
    });

    group('instruments (schema 20, #1197)', () {
      const pad = SessionInstrument(
        id: 'a1-0',
        slot: 1,
        name: 'Pad',
        sound: SessionPatchSound(soundId: 'pad', params: [42, 60, 72.5]),
        midi: SessionMidiInput(
          enabled: true,
          layer: false,
          deviceId: 'usb:1234:5678:Keystation',
          channel: 2,
          low: 48,
          high: 84,
          remaps: [
            SessionNoteRemap(
              trigger: 'controller',
              number: 64,
              channel: 2,
              notes: [60, 64, 67],
            ),
            SessionNoteRemap(trigger: 'note', number: 36, notes: [48]),
          ],
        ),
        keys: SessionComputerKeys(
          enabled: true,
          mappings: [
            SessionKeyMapping(key: 'A', notes: [60]),
            SessionKeyMapping(key: 'S', notes: [62, 66]),
          ],
        ),
        buttonNotes: [48, 55, 64],
      );
      const bass = SessionInstrument(
        id: 'a1-1',
        slot: 0,
        name: 'Bass',
        sound: SessionPatchSound(
          soundId: 'a sound this build lacks',
          params: [0, 100, 50],
        ),
        midi: SessionMidiInput(enabled: false, layer: false, low: 0, high: 127),
        keys: SessionComputerKeys(enabled: false, mappings: []),
        buttonNotes: [60],
      );
      const instruments = SessionInstruments(
        definitions: [pad, bass],
        tombstones: [SessionTombstone(slot: 7, name: 'Electric keys')],
      );
      final withInstruments = Session.fromJson({
        ...session.toJson(),
        'instruments': jsonDecode(jsonEncode(instruments.toJson())),
      });

      test('round-trip every instrument and tombstone field, a sound this '
          'build lacks included', () {
        expect(withInstruments.instruments, instruments);
        final written = jsonEncode(withInstruments.toJson());
        final reloaded = Session.fromJson(
          jsonDecode(written) as Map<String, dynamic>,
        );
        expect(reloaded, withInstruments);
        expect(jsonEncode(reloaded.toJson()), written);
        expect(
          reloaded.instruments.definitions.first.midi.remaps.last.channel,
          isNull,
        );
      });

      test('take part in equality, field by field', () {
        expect(withInstruments, isNot(session));
        for (final other in [
          const SessionInstruments(definitions: [pad]),
          const SessionInstruments(
            definitions: [pad, bass],
            tombstones: [SessionTombstone(slot: 7, name: 'Keys')],
          ),
          SessionInstruments(
            definitions: [
              pad,
              SessionInstrument(
                id: bass.id,
                slot: bass.slot,
                name: bass.name,
                sound: bass.sound,
                midi: const SessionMidiInput(
                  enabled: false,
                  layer: false,
                  low: 0,
                  high: 127,
                  deviceId: 'other',
                ),
                keys: bass.keys,
                buttonNotes: bass.buttonNotes,
              ),
            ],
            tombstones: instruments.tombstones,
          ),
        ]) {
          expect(other, isNot(instruments));
        }
        expect(
          SessionInstruments.fromJson(
            jsonDecode(jsonEncode(instruments.toJson())),
          ).hashCode,
          instruments.hashCode,
        );
      });

      test('the default is none, written with both keys', () {
        expect(session.instruments, const SessionInstruments());
        expect(session.toJson()['instruments'], {
          'definitions': <Object>[],
          'tombstones': <Object>[],
        });
      });

      test('the trims and pairs an older save carries are ignored, and not '
          'written back (SEG-204)', () {
        final opened = Session.fromJson({
          ...withInstruments.toJson(),
          'inputSetup': const {
            'trimDb': {'0': -6},
            'pan': {'2': -0.5},
            'pairs': {'0': 0.25},
          },
        });
        expect(opened.inputPans, {2: -0.5});
        expect(opened.toJson()['inputSetup'], {
          'pan': {'2': -0.5},
        });
        expect(
          Session.fromJson({
            ...withInstruments.toJson(),
            'inputSetup': const {
              'trimDb': {'0': -6},
            },
          }).toJson().containsKey('inputSetup'),
          isFalse,
        );
      });

      test('a lane route and a live monitor on source 33 round-trip', () {
        final routed = Session.fromJson({
          ...withInstruments.toJson(),
          'laneInputs': const {'0.1': 33, '1.0': 39},
          'monitors': const [
            {
              'input': 33,
              'mode': 'on',
              'outputMask': 3,
              'volume': 0.75,
              'muted': false,
              'encoded': '',
            },
          ],
          'inputSetup': const {
            'pan': {'33': -0.5},
          },
        });
        final reloaded = Session.fromJson(
          jsonDecode(jsonEncode(routed.toJson())) as Map<String, dynamic>,
        );
        expect(reloaded.laneInputs, {(0, 1): 33, (1, 0): 39});
        expect(reloaded.monitors.single.input, 33);
        expect(reloaded.inputPans, {33: -0.5});
        expect(reloaded, routed);
        expect(
          () => Session.fromJson({
            ...session.toJson(),
            'laneInputs': const {'0.0': 40},
          }),
          throwsFormatException,
        );
      });

      test('refuse a malformed block at decode', () {
        Map<String, dynamic> instrument(Map<String, dynamic> edit) => {
          ...jsonDecode(jsonEncode(pad.toJson())) as Map<String, dynamic>,
          ...edit,
        };
        Map<String, dynamic> midi(Map<String, dynamic> edit) => instrument({
          'midi': {...pad.midi.toJson(), ...edit},
        });
        for (final block in <Object?>[
          null,
          <String, dynamic>{'definitions': <Object>[]},
          {'definitions': <Object>[], 'tombstones': <Object>[], 'extra': 1},
          {
            'definitions': [
              instrument({
                'params': <Object>[1, 2],
              }),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              instrument({
                'params': <Object>[1, 2, 101],
              }),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              instrument({'slot': 8}),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              instrument({'id': 7}),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              instrument({'colour': 'red'}),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [instrument({})..remove('keys')],
            'tombstones': <Object>[],
          },
          {
            'definitions': [instrument({})..remove('buttonNotes')],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              instrument({
                'buttonNotes': <Object>['C3'],
              }),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              midi({'channel': '2'}),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [
              midi({
                'remaps': [
                  {
                    'trigger': 'pitchBend',
                    'number': 1,
                    'notes': [60],
                  },
                ],
              }),
            ],
            'tombstones': <Object>[],
          },
          // Two instruments in one slot, or an instrument and a label.
          {
            'definitions': [
              instrument({}),
              instrument({'id': 'b'}),
            ],
            'tombstones': <Object>[],
          },
          {
            'definitions': [instrument({})],
            'tombstones': [
              {'slot': 1, 'name': 'Old'},
            ],
          },
          // One id twice.
          {
            'definitions': [
              instrument({}),
              instrument({'slot': 2}),
            ],
            'tombstones': <Object>[],
          },
        ]) {
          expect(
            () => Session.fromJson({...session.toJson(), 'instruments': block}),
            throwsFormatException,
            reason: '$block',
          );
        }
      });
    });

    group("a device's sound (schema 21, SEG-109)", () {
      const drift = SessionInstrument(
        id: 'a1-2',
        slot: 2,
        name: 'Drift bass',
        sound: SessionAbletonSound(
          device: 'Drift',
          preset: 'Bass One',
          values: {'Filter_Frequency': 440, 'Oscillator1_Type': 2},
        ),
        midi: SessionMidiInput(enabled: false, layer: false, low: 0, high: 127),
        keys: SessionComputerKeys(enabled: false, mappings: []),
        buttonNotes: [60],
      );
      const unknown = SessionInstrument(
        id: 'a1-3',
        slot: 3,
        name: 'Glass',
        sound: SessionAbletonSound(
          device: 'A device this build lacks',
          preset: 'Glass',
          values: {},
        ),
        midi: SessionMidiInput(enabled: false, layer: false, low: 0, high: 127),
        keys: SessionComputerKeys(enabled: false, mappings: []),
        buttonNotes: [60],
      );
      const rack = SessionInstrument(
        id: 'a1-4',
        slot: 4,
        name: 'Rack',
        sound: SessionAbletonSound(
          device: 'InstrumentVector',
          preset: 'Rack',
          values: {'Volume': 1},
          wavetables: ['Wavetables/Test/Ramp.wav'],
          zones: [
            SessionSampleZone(
              place: 'Samples/Test/Click.wav',
              values: {'RootKey': 60},
            ),
          ],
          effects: [
            SessionSoundEffect(device: 'Saturator', values: {'PreDrive': 6}),
          ],
          chains: [
            SessionSoundChain(
              sound: SessionAbletonSound(
                device: 'Drift',
                preset: 'Kick',
                values: {'Volume': 1},
              ),
              noteEffects: [
                SessionSoundEffect(device: 'MidiPitcher', values: {'Pitch': 7}),
              ],
              rests: SessionChainRests(modulation: 1, pressure: 0, slide: 0.5),
              pad: SessionChainPad(note: 36, plays: 60, choke: 1),
              output: 1,
              sends: [0.5, 0],
            ),
            SessionSoundChain(
              sound: SessionAbletonSound(
                device: 'Drift',
                preset: 'Low',
                values: {},
                chains: [
                  SessionSoundChain(
                    sound: SessionAbletonSound(
                      device: 'Drift',
                      preset: 'Inner',
                      values: {},
                    ),
                  ),
                ],
              ),
              keys: SessionChainRange(high: 59, fadeHigh: 48),
              velocities: SessionChainRange(low: 1, fadeLow: 40),
            ),
          ],
          returns: [
            SessionSoundReturn(
              effects: [
                SessionSoundEffect(
                  device: 'Hybrid',
                  values: {'On': 1},
                  samples: ['Samples/Test/Room.wav'],
                ),
              ],
              sends: [0, 0.25],
            ),
            SessionSoundReturn(output: 0),
          ],
        ),
        midi: SessionMidiInput(enabled: false, layer: false, low: 0, high: 127),
        keys: SessionComputerKeys(enabled: false, mappings: []),
        buttonNotes: [60],
      );
      const instruments = SessionInstruments(
        definitions: [drift, unknown, rack],
      );

      test('round-trips its device, preset and values as written, a device '
          'this build lacks included', () {
        final json = jsonDecode(jsonEncode(drift.toJson())) as Map;
        expect(json.containsKey('soundId'), isFalse);
        expect(json.containsKey('params'), isFalse);
        expect(json['ableton'], {
          'device': 'Drift',
          'preset': 'Bass One',
          'values': {'Filter_Frequency': 440.0, 'Oscillator1_Type': 2.0},
        });
        final reloaded = Session.fromJson({
          ...session.toJson(),
          'instruments': jsonDecode(jsonEncode(instruments.toJson())),
        });
        expect(reloaded.instruments, instruments);
        expect(
          SessionInstruments.fromJson(
            jsonDecode(jsonEncode(instruments.toJson())),
          ).hashCode,
          instruments.hashCode,
        );
        expect(
          drift,
          isNot(
            SessionInstrument(
              id: drift.id,
              slot: drift.slot,
              name: drift.name,
              sound: const SessionAbletonSound(
                device: 'Drift',
                preset: 'Bass One',
                values: {'Filter_Frequency': 880, 'Oscillator1_Type': 2},
              ),
              midi: drift.midi,
              keys: drift.keys,
              buttonNotes: drift.buttonNotes,
            ),
          ),
        );
      });

      test('refuses a malformed sound at decode', () {
        Map<String, dynamic> written(Map<String, dynamic> edit) => {
          ...jsonDecode(jsonEncode(drift.toJson())) as Map<String, dynamic>,
          ...edit,
        };
        Map<String, dynamic> ableton(Map<String, dynamic> edit) => written({
          'ableton': {
            ...(drift.sound as SessionAbletonSound).toJson()['ableton']
                as Map<String, dynamic>,
            ...edit,
          },
        });
        for (final definition in [
          // A patch's keys beside a device's sound.
          written({'soundId': 'pad'}),
          written({
            'params': <Object>[1, 2, 3],
          }),
          written({'ableton': 'Drift'}),
          ableton({'preset': 3}),
          ableton({'device': null}),
          ableton({'values': <Object>[]}),
          ableton({
            'values': {'Filter_Frequency': 'high'},
          }),
          ableton({'extra': true}),
          ableton({
            'wavetables': <Object>[1],
          }),
          ableton({
            'zones': <Object>[
              {'place': 'Click.wav'},
            ],
          }),
          ableton({
            'effects': <Object>[
              {'device': 'Saturator', 'values': 6},
            ],
          }),
          for (final chain in [
            <String, dynamic>{},
            {
              'pad': [36, 60],
            },
            {
              'keys': [0, 127],
            },
            {'output': 0.5},
            {
              'sends': ['loud'],
            },
            {
              'noteEffects': ['Pitch'],
            },
            {
              'rests': <Object>[1],
            },
            {
              'rests': {'slide': 1.5},
            },
            {
              'rests': {'slide': null},
            },
          ])
            ableton({
              'chains': <Object>[
                {if (chain.isNotEmpty) 'sound': _inner, ...chain},
              ],
            }),
          ableton({
            'returns': <Object>[
              {'effects': 1},
            ],
          }),
          {...ableton({})}..['ableton'] = <String, dynamic>{'device': 'Drift'},
        ]) {
          expect(
            () => Session.fromJson({
              ...session.toJson(),
              'instruments': {
                'definitions': [definition],
                'tombstones': const <Object>[],
              },
            }),
            throwsFormatException,
            reason: '$definition',
          );
        }
      });
    });

    test('schema 9 keeps output setup and all four nullable override maps', () {
      final manifest = session.toJson()
        ..['tracks'] = <Object>[]
        ..['outputSetup'] = {
          'level': {'1': 0.5},
          'muted': {'1': true},
          'mono': {'0': true},
          'balance': {'0': -0.25},
        }
        ..['trackRecordTimingOverrides'] = {'0': 'bar'}
        ..['trackOverdubDecayOverrides'] = {'1': 30}
        ..['trackOneShotOverrides'] = {'2': false}
        ..['trackLengthPresetOverrides'] = {'3': 0};
      final parsed = Session.fromJson(manifest);
      final roundTrip = Session.fromJson(
        jsonDecode(jsonEncode(parsed.toJson())) as Map<String, dynamic>,
      );
      expect(
        roundTrip.outputSetup,
        const SessionOutputSetup(
          level: {1: .5},
          muted: {1: true},
          mono: {0: true},
          balance: {0: -.25},
        ),
      );
      expect(roundTrip.trackRecordTimingOverrides, {0: RecordTiming.bar});
      expect(roundTrip.trackOverdubDecayOverrides, {1: 30});
      expect(roundTrip.trackOneShotOverrides, {2: false});
      expect(roundTrip.trackLengthPresetOverrides, {3: 0});
    });

    test('invalid output facts in schema 9 are rejected', () {
      final manifest = session.toJson();
      expect(
        () => Session.fromJson(
          manifest
            ..['outputSetup'] = {
              'muted': {'0': 'yes'},
            },
        ),
        throwsFormatException,
      );
      expect(
        () => Session.fromJson(
          session.toJson()
            ..['outputSetup'] = {
              'level': {'16': .5},
            },
        ),
        throwsFormatException,
      );
    });

    group('the All tracks chain (schema v9)', () {
      test('round-trips as an opaque envelope string', () {
        const encoded = '{"chainEnabled":true,"entries":[{"type":1}]}';
        final json = Session(
          sampleRate: session.sampleRate,
          channels: session.channels,
          baseLengthFrames: session.baseLengthFrames,
          tracks: session.tracks,
          allTracksChain: encoded,
        ).toJson();
        expect(json['allTracksChain'], encoded);
        expect(Session.fromJson(json).allTracksChain, encoded);
      });

      test('a current manifest requires the All tracks field', () {
        final json = session.toJson()..remove('allTracksChain');
        expect(() => Session.fromJson(json), throwsA(isA<TypeError>()));
      });

      test('schema 8 is not silently upgraded to schema 9', () {
        final json = session.toJson()..['version'] = 8;
        expect(
          () => Session.fromJson(json),
          throwsA(isA<SessionUnsupportedVersion>()),
        );
      });
    });

    group('monitor volume', () {
      for (final value in [-0.1, 1.01, double.nan, double.infinity]) {
        test('refuses invalid saved gain $value', () {
          final json = const SessionMonitor(
            input: 0,
            mode: 'on',
            outputMask: 3,
            volume: 1,
            muted: false,
            encoded: '[]',
          ).toJson()..['volume'] = value;
          expect(() => SessionMonitor.fromJson(json), throwsFormatException);
        });
      }
      for (final value in [0.0, 0.5, 1.0]) {
        test('round-trips accepted gain $value', () {
          final monitor = SessionMonitor(
            input: 0,
            mode: 'on',
            outputMask: 3,
            volume: value,
            muted: false,
            encoded: '[]',
          );
          expect(SessionMonitor.fromJson(monitor.toJson()), monitor);
        });
      }
    });

    group('monitor gate (schema 9)', () {
      test('a named gate round-trips', () {
        const monitor = SessionMonitor(
          input: 2,
          mode: 'auto',
          outputMask: 0x3,
          volume: 1,
          muted: false,
          encoded: '',
        );

        expect(monitor.toJson()['mode'], 'auto');
        expect(SessionMonitor.fromJson(monitor.toJson()), monitor);
      });

      test('a current-schema monitor requires its mode', () {
        final json = const SessionMonitor(
          input: 2,
          mode: 'on',
          outputMask: 0x3,
          volume: 1,
          muted: false,
          encoded: '',
        ).toJson()..remove('mode');
        expect(() => SessionMonitor.fromJson(json), throwsFormatException);
      });

      test('participates in equality — two monitors differing only in their '
          'gate are different monitors', () {
        const on = SessionMonitor(
          input: 0,
          mode: 'on',
          outputMask: 0x3,
          volume: 1,
          muted: false,
          encoded: '',
        );
        const auto = SessionMonitor(
          input: 0,
          mode: 'auto',
          outputMask: 0x3,
          volume: 1,
          muted: false,
          encoded: '',
        );

        expect(on, isNot(auto));
        expect(on.hashCode, isNot(auto.hashCode));
      });
    });

    test('writes no pedal map: the console owns the pedal map (SEG-197)', () {
      expect(session.toJson(), isNot(contains('pedalBindings')));
    });

    test('rejects malformed and duplicate output destinations', () {
      for (final bus in [-1, 16, 0.5, '1']) {
        final json = session.toJson()
          ..['outputChains'] = [
            {'bus': bus, 'encoded': ''},
          ];
        expect(() => Session.fromJson(json), throwsFormatException);
      }
      final json = session.toJson()
        ..['outputChains'] = [
          {'bus': 1, 'encoded': ''},
          {'bus': 1, 'encoded': ''},
        ];
      expect(() => Session.fromJson(json), throwsFormatException);
    });

    test('serializes the bus stages (Track + outputs)', () {
      final json = session.toJson();
      expect(json['trackChains'], [
        {'channel': 0, 'encoded': '{"chainEnabled":false,"entries":[{"t":3}]}'},
        {'channel': 1, 'encoded': '{"chainEnabled":true,"entries":[]}'},
      ]);
      expect(json['outputChains'], [
        {'bus': 0, 'encoded': '{"chainEnabled":true,"entries":[{"t":9}]}'},
      ]);
    });

    test('round-trips bus-stage chain strings byte-intact', () {
      final json = jsonDecode(jsonEncode(session.toJson()));
      final loaded = Session.fromJson(json as Map<String, dynamic>);
      expect(loaded.trackChains, hasLength(2));
      expect(loaded.trackChains[0].channel, 0);
      expect(
        loaded.trackChains[0].encoded,
        '{"chainEnabled":false,"entries":[{"t":3}]}',
      );
      // A track whose chain is empty but whose flag is set still round-trips —
      // the flag lives inside the string, so an "empty" chain is not nothing.
      expect(
        loaded.trackChains[1].encoded,
        '{"chainEnabled":true,"entries":[]}',
      );
      expect(loaded.outputChains.single.bus, 0);
      expect(
        loaded.outputChains.single.encoded,
        '{"chainEnabled":true,"entries":[{"t":9}]}',
      );
      expect(loaded, session);
    });

    test('save -> load -> save is byte-idempotent (the manifest a load '
        're-serializes is the manifest it read; slot ids ride the opaque chain '
        'strings, so nothing is re-minted here)', () {
      final written = jsonEncode(session.toJson());
      final reloaded = Session.fromJson(
        jsonDecode(written) as Map<String, dynamic>,
      );
      expect(jsonEncode(reloaded.toJson()), written);
    });

    test('rejects a prior schema even when its fields parse', () {
      final json = session.toJson()..['version'] = 7;
      expect(
        () => Session.fromJson(json),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
    });

    test('serializes every tempo/click/count-in field', () {
      final json = session.toJson();
      expect(json['tempoBpm'], 128.5);
      expect(json['tempoSource'], 'manual');
      expect(json['tsNum'], 6);
      expect(json['tsDen'], 8);
      expect(json['quantizeDiv'], 'eighth');
      expect(json['loopBars'], 5);
      expect(json['clickMode'], 'rec');
      expect(json['clickOutputMask'], 0x3);
      expect(json['clickVolume'], 0.75);
      expect(json['countInBars'], 2);
      expect(json['looperMode'], 'band');
      expect(json['primaryTrack'], 1);
      expect(json['rhythmTracks'], [1, 2]);
      expect(json['defaultOneShot'], isTrue);
      expect(json['trackOneShotOverrides'], {'0': true, '2': false});
      expect(json['defaultLengthPresetBars'], 8);
      expect(json['trackLengthPresetOverrides'], {'0': 4, '2': 8});
    });

    test('round-trips settings independently of recorded tracks', () {
      final loaded = Session.fromJson(
        jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
      );
      expect(loaded, session);
      expect(loaded.defaultOneShot, isTrue);
      expect(loaded.trackOneShotOverrides, {0: true, 2: false});
      expect(loaded.trackRecordTimingOverrides, {
        0: RecordTiming.bar,
        2: RecordTiming.eighth,
      });
      expect(loaded.trackOverdubDecayOverrides, {0: 30, 2: 25});
      expect(loaded.trackLengthPresetOverrides, {0: 4, 2: 8});
      expect(loaded.defaultLengthPresetBars, 8);
      expect(loaded.trackOneShotOverrides.containsKey(1), isFalse);
      expect(loaded.tracks.map((track) => track.channel), [0, 1]);
      expect(loaded.syncTempo, isFalse);
      expect(loaded.recDub, isTrue);
      expect(loaded.autoRecord, isTrue);
    });

    test('rejects invalid whole-track gain facts', () {
      for (final invalid in [
        {'8': .5},
        {'0': -0.1},
        {'0': 2.1},
        {'0': 'unity'},
      ]) {
        expect(
          () => Session.fromJson(session.toJson()..['trackLevels'] = invalid),
          throwsFormatException,
        );
      }
    });

    test('all-empty sessions retain explicit defaults and Use default', () {
      const empty = Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 0,
        tracks: [],
        recordTiming: RecordTiming.bar,
        overdubDecay: 25,
        trackRecordTimingOverrides: {0: RecordTiming.bar},
        trackOverdubDecayOverrides: {0: 25, 1: 0},
        trackOneShotOverrides: {0: false, 1: true},
        trackLengthPresetOverrides: {0: 4},
        trackLevels: {7: .65},
      );
      final loaded = Session.fromJson(
        jsonDecode(jsonEncode(empty.toJson())) as Map<String, dynamic>,
      );
      expect(loaded.tracks, isEmpty);
      expect(loaded.trackRecordTimingOverrides, {0: RecordTiming.bar});
      expect(loaded.trackOverdubDecayOverrides, {0: 25, 1: 0});
      expect(loaded.trackOneShotOverrides, {0: false, 1: true});
      expect(loaded.trackLengthPresetOverrides, {0: 4});
      expect(loaded.trackLevels, {7: .65});
      expect(loaded, empty);
      expect(loaded.hashCode, empty.hashCode);
    });

    test('equality distinguishes each setting from its default', () {
      final variants = <String, Object>{
        'loopBars': 0,
        'recordTiming': 'bar',
        'overdubDecay': 60,
        'defaultOneShot': false,
        'syncTempo': true,
        'recDub': false,
        'autoRecord': false,
        'trackRecordTimingOverrides': {'0': 'bar'},
        'trackOverdubDecayOverrides': {'0': 30},
        'trackOneShotOverrides': {'0': true},
        'trackLengthPresetOverrides': {'0': 4},
        'trackLevels': {'7': .65},
      };
      for (final entry in variants.entries) {
        final changed = Session.fromJson(
          session.toJson()..[entry.key] = entry.value,
        );
        expect(changed, isNot(session), reason: entry.key);
      }
    });

    test('override map equality and hashing ignore insertion order', () {
      final reordered = Session.fromJson(
        session.toJson()
          ..['trackOneShotOverrides'] = {'2': false, '0': true}
          ..['trackRecordTimingOverrides'] = {'2': 'eighth', '0': 'bar'}
          ..['trackOverdubDecayOverrides'] = {'2': 25, '0': 30}
          ..['trackLengthPresetOverrides'] = {'2': 8, '0': 4},
      );
      expect(reordered, session);
      expect(reordered.hashCode, session.hashCode);
    });

    test('requires an integer version field', () {
      final absent = session.toJson()..remove('version');
      final fractional = session.toJson()..['version'] = 8.5;
      expect(() => Session.fromJson(absent), throwsFormatException);
      expect(() => Session.fromJson(fractional), throwsFormatException);
    });

    test('serializes tracks as per-lane layers', () {
      final json = session.toJson();
      final track0 = (json['tracks'] as List).first as Map<String, dynamic>;
      expect(track0['lanes'], hasLength(2));
      final lane0 = (track0['lanes'] as List).first as Map<String, dynamic>;
      expect(lane0, {
        'lane': 0,
        'volume': 0.8,
        'muted': false,
        'outputMask': 0x3,
        'inputChannel': 0,
        'recordedInput': -1,
        'layers': [
          {'file': 'track0_lane0_L0.wav'},
        ],
        'history': <Object>[],
        'undoCount': 0,
        'redoCount': 0,
      });
    });

    test('does not migrate a stem-only track into a lane', () {
      final track = {
        'channel': 0,
        'multiple': 1,
        'lengthFrames': 96000,
        'stem': 'track0.wav',
        'fadeAmount': 1,
        'reversed': false,
      };
      expect(() => SessionTrack.fromJson(track), throwsA(isA<TypeError>()));
    });

    test('tracks, lanes, layers, chains, and monitors have value equality', () {
      expect(session.tracks.first, isNot(session.tracks[1]));
      expect(session.tracks.first, session.tracks.first);
      expect(
        session.tracks.first.lanes.first,
        isNot(session.tracks.first.lanes[1]),
      );
      expect(
        session.tracks.first.lanes.first,
        session.tracks.first.lanes.first,
      );
      expect(
        const SessionLayer(file: 'a.wav'),
        isNot(const SessionLayer(file: 'b.wav')),
      );
      expect(session.laneChains.first, isNot(session.laneChains[1]));
      expect(session.monitors.first, session.monitors.first);
      expect(session.trackChains.first, isNot(session.trackChains[1]));
      const sameTrackChain = SessionTrackChain(
        channel: 0,
        encoded: '{"chainEnabled":false,"entries":[{"t":3}]}',
      );
      expect(session.trackChains.first, sameTrackChain);
      expect(session.trackChains.first.hashCode, sameTrackChain.hashCode);
    });

    test('liveIndex tracks undoCount', () {
      const lane = SessionLane(
        lane: 0,
        volume: 1,
        muted: false,
        outputMask: 0x3,
        inputChannel: 0,
        history: TrackHistory([
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.layer),
        ], undoCount: 2),
        layers: [
          SessionLayer(file: 'u0.wav'),
          SessionLayer(file: 'u1.wav'),
          SessionLayer(file: 'live.wav'),
          SessionLayer(file: 'r0.wav'),
        ],
      );
      expect(lane.liveIndex, 2);
      expect(lane.layers[lane.liveIndex].file, 'live.wav');
    });

    test('rejects a newer, incompatible manifest version', () {
      final json = session.toJson()..['version'] = Session.formatVersion + 1;
      expect(
        () => Session.fromJson(json),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
    });

    test('rejects a newer manifest (an extra unknown field does not '
        'change the outcome) via the existing version-gate check', () {
      final json = session.toJson()
        ..['version'] = Session.formatVersion + 1
        // A field a hypothetical future schema might add — proves the
        // rejection is purely the version-number gate, not incidentally
        // triggered by an unparseable shape.
        ..['bandGroups'] = [
          {'name': 'chorus'},
        ];
      expect(
        () => Session.fromJson(json),
        throwsA(
          isA<SessionUnsupportedVersion>()
              .having((e) => e.version, 'version', Session.formatVersion + 1)
              .having((e) => e.supported, 'supported', Session.formatVersion),
        ),
      );
    });

    /// Track 0's lane maps in [json]: both lanes share one history, so a
    /// history edit applies to each.
    List<Map<String, dynamic>> track0Lanes(Map<String, dynamic> json) => [
      for (final lane
          in ((json['tracks'] as List).first as Map<String, dynamic>)['lanes']
              as List)
        lane as Map<String, dynamic>,
    ];

    /// Gives every lane of track 0 [history] (`{kind, skipped}` maps) with
    /// [undoCount] entries on the undo side and [layers] image files.
    Map<String, dynamic> withHistory(
      List<Map<String, Object>> history, {
      required int undoCount,
      required int layers,
    }) {
      final json = session.toJson();
      for (final lane in track0Lanes(json)) {
        lane
          ..['history'] = history
          ..['undoCount'] = undoCount
          ..['redoCount'] = history.length - undoCount
          ..['layers'] = [
            for (var i = 0; i < layers; i++) {'file': 'x$i.wav'},
          ];
      }
      return json;
    }

    test('rejects a lane whose layer count disagrees with its history', () {
      // Two undo entries + live name 3 images but the lane lists 1.
      final json = session.toJson();
      track0Lanes(json).first
        ..['history'] = [
          {'kind': 'layer', 'skipped': 0},
          {'kind': 'layer', 'skipped': 0},
        ]
        ..['undoCount'] = 2
        ..['redoCount'] = 0;
      expect(
        () => Session.fromJson(json),
        throwsA(isA<SessionCorruptLayers>()),
      );
    });

    test('rejects a lane claiming more layers than the pool cap', () {
      final json = withHistory(
        [
          for (var i = 0; i < SessionLane.maxLayers; i++)
            {'kind': 'layer', 'skipped': 0},
        ],
        undoCount: SessionLane.maxLayers,
        layers: SessionLane.maxLayers + 1,
      );
      expect(
        () => Session.fromJson(json),
        throwsA(
          isA<SessionCorruptLayers>().having(
            (e) => e.reason,
            'reason',
            contains('cap'),
          ),
        ),
      );
    });

    test('rejects a lane with a negative undo/redo count', () {
      final json = withHistory(const [], undoCount: 0, layers: 1);
      track0Lanes(json).first
        ..['undoCount'] = -1
        ..['redoCount'] = 1;
      expect(
        () => Session.fromJson(json),
        throwsA(isA<SessionCorruptLayers>()),
      );
    });

    test('accepts a lane at exactly the pool cap', () {
      final json = withHistory(
        [
          for (var i = 0; i < SessionLane.maxLayers - 1; i++)
            {'kind': 'layer', 'skipped': 0},
        ],
        undoCount: SessionLane.maxLayers - 1,
        layers: SessionLane.maxLayers,
      );
      final loaded = Session.fromJson(json);
      expect(loaded.tracks.first.lanes.first.layers, hasLength(256));
    });

    group('history (#1164)', () {
      // Undo side: two overdubs and a Peel above them. Redo side: the marker
      // of an undone Peel (it re-peels the overdub), a layer, and the Clear
      // point as the deepest entry, so 3 + 1 + 2 images.
      const peelHistory = [
        {'kind': 'layer', 'skipped': 0},
        {'kind': 'layer', 'skipped': 0},
        {'kind': 'peel', 'skipped': 0},
        {'kind': 'peel', 'skipped': 1},
        {'kind': 'layer', 'skipped': 0},
        {'kind': 'clear', 'skipped': 0},
      ];

      test('round-trips every kind, skipped counts and redo markers', () {
        final json = withHistory(peelHistory, undoCount: 3, layers: 6);
        final lane = Session.fromJson(json).tracks.first.lanes.first;
        expect(lane.history.entries, const [
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.peel),
          HistoryEntry(HistoryKind.peel, skipped: 1),
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.clear),
        ]);
        expect(lane.undoCount, 3);
        expect(lane.redoCount, 3);
        final again = Session.fromJson(
          jsonDecode(jsonEncode(Session.fromJson(json).toJson()))
              as Map<String, dynamic>,
        );
        expect(again, Session.fromJson(json));
        expect(
          track0Lanes(Session.fromJson(json).toJson()).first['history'],
          peelHistory,
        );
      });

      test('round-trips length edits with their playhead maps (#1168)', () {
        const lengthHistory = [
          {'kind': 'length', 'skipped': 0, 'start': 0},
          {'kind': 'layer', 'skipped': 0},
          {'kind': 'length', 'skipped': 0, 'start': -96000},
        ];
        final json = withHistory(lengthHistory, undoCount: 2, layers: 4);
        final lane = Session.fromJson(json).tracks.first.lanes.first;
        expect(lane.history.entries, const [
          HistoryEntry(HistoryKind.length),
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.length, start: -96000),
        ]);
        // A length edit always writes its map, even zero; others never do.
        expect(
          track0Lanes(Session.fromJson(json).toJson()).first['history'],
          lengthHistory,
        );
      });

      test('a redo marker takes no image; an undo Peel takes one', () {
        // Treating the marker as an image (7 layers) is as corrupt as
        // dropping the undo Peel's image (5).
        for (final layers in [5, 7]) {
          expect(
            () => Session.fromJson(
              withHistory(peelHistory, undoCount: 3, layers: layers),
            ),
            throwsA(isA<SessionCorruptLayers>()),
          );
        }
      });

      test('rejects malformed entries before anything else', () {
        for (final entry in <Object>[
          {'kind': 'overdub', 'skipped': 0},
          {'kind': 'layer'},
          {'kind': 'layer', 'skipped': 0.5},
          {'kind': 1, 'skipped': 0},
          {'kind': 'layer', 'skipped': 0, 'slot': 3},
          {'kind': 'length', 'skipped': 0, 'start': 0.5},
          {'kind': 'length', 'skipped': 0, 'start': 0, 'slot': 3},
          'layer',
        ]) {
          final json = withHistory(
            [
              {'kind': 'layer', 'skipped': 0},
            ],
            undoCount: 1,
            layers: 2,
          );
          for (final lane in track0Lanes(json)) {
            lane['history'] = [entry];
          }
          expect(() => Session.fromJson(json), throwsFormatException);
        }
        final missing = session.toJson();
        track0Lanes(missing).first.remove('history');
        expect(() => Session.fromJson(missing), throwsFormatException);
      });

      test('rejects entries the engine could not rebuild', () {
        final cases = <(List<Map<String, Object>>, int, int)>[
          // A Clear point beneath the live image.
          (
            [
              {'kind': 'clear', 'skipped': 0},
            ],
            1,
            2,
          ),
          // A playhead map on a kind that has none (#1168).
          (
            [
              {'kind': 'layer', 'skipped': 0, 'start': 4},
            ],
            1,
            2,
          ),
          // A skipped count on a kind that has none, and a negative one.
          (
            [
              {'kind': 'layer', 'skipped': 1},
            ],
            1,
            2,
          ),
          (
            [
              {'kind': 'peel', 'skipped': -1},
            ],
            1,
            2,
          ),
        ];
        for (final (history, undoCount, layers) in cases) {
          expect(
            () => Session.fromJson(
              withHistory(history, undoCount: undoCount, layers: layers),
            ),
            throwsA(isA<SessionCorruptLayers>()),
          );
        }
        // Counts that disagree with the entries.
        final json = withHistory(peelHistory, undoCount: 3, layers: 6);
        track0Lanes(json).first['redoCount'] = 2;
        expect(
          () => Session.fromJson(json),
          throwsA(isA<SessionCorruptLayers>()),
        );
      });

      /// Expects the history to be refused with a reason containing [reason].
      void expectRefused(
        List<Map<String, Object>> history, {
        required int undoCount,
        required int layers,
        required String reason,
      }) {
        expect(
          () => Session.fromJson(
            withHistory(history, undoCount: undoCount, layers: layers),
          ),
          throwsA(
            isA<SessionCorruptLayers>().having(
              (e) => e.reason,
              'reason',
              contains(reason),
            ),
          ),
        );
      }

      test('refuses a Clear point that is not the deepest Redo entry', () {
        // Clear drops the Redo branch, so nothing can sit beneath it: a Redo
        // of this Clear would discard the layer below.
        expectRefused(
          const [
            {'kind': 'layer', 'skipped': 0},
            {'kind': 'clear', 'skipped': 0},
            {'kind': 'layer', 'skipped': 0},
          ],
          undoCount: 1,
          layers: 4,
          reason: 'not the deepest',
        );
        expectRefused(
          const [
            {'kind': 'clear', 'skipped': 0},
            {'kind': 'clear', 'skipped': 0},
          ],
          undoCount: 0,
          layers: 3,
          reason: 'not the deepest',
        );
      });

      test('refuses a Redo marker with nothing to peel', () {
        // A length edit on top blocks Peel, and an empty Undo side has
        // nothing beneath the original: Redo would refuse forever and strand
        // the layer below the marker.
        expectRefused(
          const [
            {'kind': 'length', 'skipped': 0, 'start': 0},
            {'kind': 'peel', 'skipped': 0},
            {'kind': 'layer', 'skipped': 0},
          ],
          undoCount: 1,
          layers: 3,
          reason: 'no layer to peel',
        );
        expectRefused(
          const [
            {'kind': 'peel', 'skipped': 0},
          ],
          undoCount: 0,
          layers: 1,
          reason: 'no layer to peel',
        );
        // A marker reached after an earlier Redo re-files a layer is fine.
        final json = withHistory(
          const [
            {'kind': 'length', 'skipped': 0, 'start': 0},
            {'kind': 'layer', 'skipped': 0},
            {'kind': 'peel', 'skipped': 0},
          ],
          undoCount: 1,
          layers: 3,
        );
        expect(Session.fromJson(json).tracks.first.lanes.first.redoCount, 2);
      });

      test('refuses an oversized skipped count', () {
        // Only an overdub sits beneath the Peel, yet it claims to have
        // skipped one Peel entry: Undo would re-insert out of order.
        expectRefused(
          const [
            {'kind': 'layer', 'skipped': 0},
            {'kind': 'layer', 'skipped': 0},
            {'kind': 'peel', 'skipped': 1},
          ],
          undoCount: 3,
          layers: 4,
          reason: 'only 0 sit beneath',
        );
        // No stack holds that many entries.
        expectRefused(
          const [
            {'kind': 'peel', 'skipped': 256},
          ],
          undoCount: 1,
          layers: 2,
          reason: 'invalid skipped count 256',
        );
        // Pool eviction removes the oldest entries, so a run of Peel entries
        // that reaches the bottom may be shorter than a skipped count.
        final evicted = withHistory(
          const [
            {'kind': 'peel', 'skipped': 0},
            {'kind': 'peel', 'skipped': 3},
          ],
          undoCount: 2,
          layers: 3,
        );
        expect(Session.fromJson(evicted).tracks.first.lanes.first.undoCount, 2);
      });

      test('rejects lanes of one track with different histories', () {
        final json = withHistory(
          [
            {'kind': 'layer', 'skipped': 0},
          ],
          undoCount: 1,
          layers: 2,
        );
        track0Lanes(json).last['history'] = [
          {'kind': 'peel', 'skipped': 0},
        ];
        expect(
          () => Session.fromJson(json),
          throwsA(isA<SessionCorruptLayers>().having((e) => e.lane, 'lane', 1)),
        );
      });
    });
  });

  group('forNewLoop', () {
    test('drops the tracks, the grid, the crown and the name, and keeps '
        'every other field', () {
      final source = Session.fromJson({
        ...session.toJson(),
        'name': 'Evening loop',
        'loopBars': 4,
        'loopBeats': 24,
        'primaryTrack': 0,
        'tempoBpm': 96,
        'tempoSource': 'manual',
        'countInBars': 2,
        'instruments': const {
          'definitions': <Object>[],
          'tombstones': [
            {'slot': 2, 'name': 'Keys'},
          ],
        },
      });

      final json = source.toJson()
        ..remove('name')
        ..['tracks'] = <Object?>[]
        ..['baseLengthFrames'] = 0
        ..['loopBars'] = 0
        ..['loopBeats'] = 0
        ..['primaryTrack'] = -1;
      expect(jsonEncode(source.forNewLoop().toJson()), jsonEncode(json));
    });

    test("a template's chains replace the session's (#1513)", () {
      const trackChains = [SessionTrackChain(channel: 0, encoded: 'rack')];
      const laneChains = [
        SessionLaneChain(channel: 5, lane: 0, encoded: 'lane'),
      ];

      final next = session.forNewLoop(
        trackChains: trackChains,
        laneChains: laneChains,
      );

      expect(next.trackChains, trackChains);
      expect(next.laneChains, laneChains);
      expect(next.allTracksChain, session.allTracksChain);
    });

    test("a template's inputs replace the session's (SEG-280)", () {
      final next = session.forNewLoop(
        laneInputs: const {(0, 0): 1},
        laneOutputs: const {(0, 0): 2},
        laneCounts: const {0: 1},
      );

      expect(next.laneInputs, {(0, 0): 1});
      expect(next.laneOutputs, {(0, 0): 2});
      expect(next.laneCounts, {0: 1});
    });

    test('without the setup, the effects and the tempo go and the routing '
        'stays (SEG-235)', () {
      final source = Session.fromJson({
        ...session.toJson(),
        'tempoBpm': 96,
        'allTracksChain': 'bus',
        'trackChains': const [
          {'channel': 0, 'encoded': 'rack'},
        ],
      });

      final next = source.forNewLoop(keepSetup: false);

      expect(next.trackChains, isEmpty);
      expect(next.laneChains, isEmpty);
      expect(next.outputChains, isEmpty);
      expect(next.allTracksChain, isEmpty);
      expect(next.tempoBpm, 0);
      expect(next.tempoSource, TempoSource.none);
      expect(next.monitors.map((m) => m.encoded), everyElement(isEmpty));
      expect(
        next.monitors.map((m) => m.input),
        source.monitors.map((m) => m.input),
      );
      expect(next.tsNum, source.tsNum);
    });
  });
}
