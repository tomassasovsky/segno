import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno_engine/segno_engine.dart' hide TrackState;

void main() {
  test('capture facts survive alongside the configured destination map', () {
    final configured = BuiltInEffect(type: TrackEffectType.delay);
    final captured = BuiltInEffect(type: TrackEffectType.drive);
    final before = PerformanceArmSnapshot(
      masterGain: 1,
      limiterEnabled: false,
      limiterCeiling: 0.99,
      latencyOffsetFrames: 0,
      outputChains: [
        PerformanceOutputChain(
          bus: 1,
          effects: [EffectSnapshot(configured.toJson())],
        ),
      ],
    );
    final finalArm = before.withCapture(
      followOutput: false,
      captureBus: 1,
      captureMask: 12,
      outputEnabledMask: 12,
      outputLevel: 0.7,
      outputMuted: false,
      outputEffects: [EffectSnapshot(captured.toJson())],
      outputChainEnabled: false,
    );
    final decoded = PerformanceArmSnapshot.fromJson(finalArm.toJson());
    expect(decoded.outputChains.single.bus, 1);
    expect(
      decoded.outputChains.single.effects.single.toJson(),
      configured.toJson(),
    );
    expect(decoded.outputEffects.single.toJson(), captured.toJson());
    expect(decoded.outputChainEnabled, isFalse);
    expect(decoded.captureMask, 12);
  });

  group('PerformanceLaneSnapshot', () {
    test('round-trips a settled lane through JSON', () {
      final lane = PerformanceLaneSnapshot(
        lane: 1,
        lengthFrames: 480,
        deferred: false,
        pcmFile: 'loops/track0-lane1.wav',
        effects: [
          EffectSnapshot(BuiltInEffect(type: TrackEffectType.reverb).toJson()),
        ],
      );
      final decoded = PerformanceLaneSnapshot.fromJson(lane.toJson());
      expect(decoded.lane, 1);
      expect(decoded.lengthFrames, 480);
      expect(decoded.deferred, isFalse);
      expect(decoded.pcmFile, 'loops/track0-lane1.wav');
      expect(
        TrackEffect.fromJson(decoded.effects.single.toJson()).typeCode,
        TrackEffectType.reverb.code,
      );
    });

    test('round-trips a deferred lane (no pcmFile, no effects key)', () {
      const lane = PerformanceLaneSnapshot(
        lane: 0,
        lengthFrames: 0,
        deferred: true,
      );
      final json = lane.toJson();
      expect(json.containsKey('pcmRef'), isFalse);
      expect(json.containsKey('effects'), isFalse);
      final decoded = PerformanceLaneSnapshot.fromJson(json);
      expect(decoded.deferred, isTrue);
      expect(decoded.pcmFile, isNull);
      expect(decoded.effects, isEmpty);
    });

    test('carries a positive takeId through JSON (#819)', () {
      const lane = PerformanceLaneSnapshot(
        lane: 0,
        lengthFrames: 480,
        deferred: false,
        pcmFile: 'loops/track1-lane0.wav',
        takeId: 3,
      );
      final json = lane.toJson();
      expect(json['takeId'], 3);
      expect(PerformanceLaneSnapshot.fromJson(json).takeId, 3);
    });

    test('omits takeId when zero and reads an absent takeId as zero', () {
      const lane = PerformanceLaneSnapshot(
        lane: 0,
        lengthFrames: 480,
        deferred: false,
        pcmFile: 'loops/track1-lane0.wav',
      );
      final json = lane.toJson();
      // Presence-keyed: a byte-identical shape to a build without take ids.
      expect(json.containsKey('takeId'), isFalse);
      expect(PerformanceLaneSnapshot.fromJson(json).takeId, 0);
    });
  });

  group('PerformanceTrackSnapshot', () {
    test('round-trips through JSON', () {
      const track = PerformanceTrackSnapshot(
        channel: 2,
        state: TrackState.playing,
        volume: 0.8,
        muted: true,
        solo: true,
        multiple: 2,
        lanes: [
          PerformanceLaneSnapshot(lane: 0, lengthFrames: 240, deferred: false),
        ],
      );
      final decoded = PerformanceTrackSnapshot.fromJson(track.toJson());
      expect(decoded.channel, 2);
      expect(decoded.state, TrackState.playing);
      expect(decoded.volume, 0.8);
      expect(decoded.muted, isTrue);
      expect(decoded.solo, isTrue);
      expect(decoded.multiple, 2);
      expect(decoded.lanes, hasLength(1));
    });

    test('solo defaults to false and reads as false when absent', () {
      const track = PerformanceTrackSnapshot(
        channel: 0,
        state: TrackState.playing,
        volume: 1,
        muted: false,
        multiple: 1,
      );
      expect(track.solo, isFalse);
      expect(track.toJson()['solo'], isFalse);

      // Manifests written before per-track solo existed carry no key.
      final legacy = Map<String, dynamic>.from(track.toJson())..remove('solo');
      expect(PerformanceTrackSnapshot.fromJson(legacy).solo, isFalse);
    });

    test('carries the lap the take was played on only when nonzero (#854)', () {
      const played = PerformanceTrackSnapshot(
        channel: 1,
        state: TrackState.playing,
        volume: 1,
        muted: false,
        multiple: 4,
        anchorLap: 2,
      );
      expect(played.toJson()['anchorLap'], 2);
      expect(PerformanceTrackSnapshot.fromJson(played.toJson()).anchorLap, 2);
      const fromLapZero = PerformanceTrackSnapshot(
        channel: 1,
        state: TrackState.playing,
        volume: 1,
        muted: false,
        multiple: 4,
      );
      expect(fromLapZero.toJson().containsKey('anchorLap'), isFalse);
      expect(
        PerformanceTrackSnapshot.fromJson(fromLapZero.toJson()).anchorLap,
        0,
      );
    });

    test('carries the name the player gave it only when it has one '
        '(#1799)', () {
      const named = PerformanceTrackSnapshot(
        channel: 0,
        state: TrackState.playing,
        volume: 1,
        muted: false,
        multiple: 1,
        name: 'Rhythm',
      );
      expect(named.toJson()['name'], 'Rhythm');
      expect(PerformanceTrackSnapshot.fromJson(named.toJson()).name, 'Rhythm');
      const unnamed = PerformanceTrackSnapshot(
        channel: 0,
        state: TrackState.playing,
        volume: 1,
        muted: false,
        multiple: 1,
      );
      expect(unnamed.toJson().containsKey('name'), isFalse);
      expect(PerformanceTrackSnapshot.fromJson(unnamed.toJson()).name, isNull);
    });
  });

  group('PerformanceArmSnapshot', () {
    test('writes the named inputs as a list in input order, and none when '
        'no input is named (#1799)', () {
      const named = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 1,
        latencyOffsetFrames: 0,
        inputNames: {2: 'Vocal', 0: 'Guitar'},
      );
      expect(named.toJson()['inputs'], [
        {'input': 0, 'name': 'Guitar'},
        {'input': 2, 'name': 'Vocal'},
      ]);
      expect(PerformanceArmSnapshot.fromJson(named.toJson()).inputNames, {
        0: 'Guitar',
        2: 'Vocal',
      });
      const unnamed = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 1,
        latencyOffsetFrames: 0,
      );
      expect(unnamed.toJson().containsKey('inputs'), isFalse);
      expect(
        PerformanceArmSnapshot.fromJson(unnamed.toJson()).inputNames,
        isEmpty,
      );
    });

    test('round-trips through JSON, including monitors', () {
      const snapshot = PerformanceArmSnapshot(
        masterGain: 0.9,
        limiterEnabled: true,
        limiterCeiling: 0.95,
        latencyOffsetFrames: 64,
        tracks: [
          PerformanceTrackSnapshot(
            channel: 0,
            state: TrackState.playing,
            volume: 1,
            muted: false,
            multiple: 1,
          ),
        ],
        monitors: [
          {
            'input': 0,
            'enabled': true,
            'outputMask': 3,
            'volume': 1.0,
            'muted': false,
            'effects': <Map<String, dynamic>>[],
          },
        ],
      );
      final decoded = PerformanceArmSnapshot.fromJson(snapshot.toJson());
      // The old master-phase anchor keys are gone (#262) — the renderer reads
      // the arm phase from events.log's LE_PLOG_PERF_ARMED fact.
      expect(snapshot.toJson().containsKey('clockFrame'), isFalse);
      expect(snapshot.toJson().containsKey('masterLenFrames'), isFalse);
      expect(decoded.masterGain, 0.9);
      expect(decoded.limiterEnabled, isTrue);
      expect(decoded.limiterCeiling, 0.95);
      expect(decoded.latencyOffsetFrames, 64);
      expect(decoded.tracks, hasLength(1));
      expect(decoded.monitors, hasLength(1));
      expect(decoded.monitors.single['input'], 0);
      // A snapshot this code writes always carries the FX-stage marker, even
      // with no bus FX to record (R20).
      expect(
        decoded.fxStagesVersion,
        PerformanceArmSnapshot.currentFxStagesVersion,
      );
      expect(decoded.trackChains, isEmpty);
      expect(decoded.outputEffects, isEmpty);
      expect(decoded.outputChainEnabled, isTrue);
      // Current captures always name their policy and channel mask.
      expect(snapshot.toJson()['followOutput'], isFalse);
      expect(snapshot.toJson().containsKey('captureBus'), isFalse);
      expect(snapshot.toJson()['captureMask'], 3);
      expect(snapshot.toJson().containsKey('outputLevel'), isFalse);
      expect(snapshot.toJson().containsKey('outputMuted'), isFalse);
      expect(decoded.followOutput, isFalse);
      expect(decoded.captureBus, 0);
      expect(decoded.outputLevel, 1);
      expect(decoded.outputMuted, isFalse);
    });

    test('round-trips the capture policy and the captured destination and '
        'its facts (slice 3b) as the keys the renderer reads', () {
      const snapshot = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 0.99,
        latencyOffsetFrames: 0,
        followOutput: true,
        captureBus: 1,
        captureMask: 0xC,
        outputLevel: 0.5,
        outputMuted: true,
      );
      final json = snapshot.toJson();
      expect(json['followOutput'], isTrue);
      expect(json['captureBus'], 1);
      expect(json['captureMask'], 0xC);
      expect(json['outputLevel'], 0.5);
      expect(json['outputMuted'], isTrue);
      final decoded = PerformanceArmSnapshot.fromJson(json);
      expect(decoded.followOutput, isTrue);
      expect(decoded.captureBus, 1);
      expect(decoded.captureMask, 0xC);
      expect(decoded.outputLevel, 0.5);
      expect(decoded.outputMuted, isTrue);
    });

    test('a manifest without a capture policy is rejected', () {
      const snapshot = PerformanceArmSnapshot(
        masterGain: 0.5,
        limiterEnabled: true,
        limiterCeiling: 0.9,
        latencyOffsetFrames: 0,
      );
      final legacy = Map<String, dynamic>.from(snapshot.toJson())
        ..remove('followOutput');
      expect(
        () => PerformanceArmSnapshot.fromJson(legacy),
        throwsFormatException,
      );
    });

    test('capture identity rejects malformed buses and masks', () {
      const snapshot = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 0.99,
        latencyOffsetFrames: 0,
      );
      final valid = snapshot.toJson();
      for (final bus in <Object?>[
        null,
        -1,
        16,
        0.5,
        1.0,
        double.infinity,
        '1',
      ]) {
        expect(
          () => PerformanceArmSnapshot.fromJson({...valid, 'captureBus': bus}),
          throwsFormatException,
          reason: 'bus $bus',
        );
      }
      for (final mask in <Object?>[
        null,
        0,
        -1,
        0.5,
        1.0,
        '1',
        0x100000000,
        0x4,
      ]) {
        expect(
          () =>
              PerformanceArmSnapshot.fromJson({...valid, 'captureMask': mask}),
          throwsFormatException,
          reason: 'mask $mask',
        );
      }
      expect(
        () => PerformanceArmSnapshot.fromJson({
          ...valid,
          'captureBus': 1,
          'captureMask': 3,
        }),
        throwsFormatException,
      );
      expect(
        PerformanceArmSnapshot.fromJson({...valid, 'captureMask': 1})
            .captureMask,
        1,
      );
    });

    test('captured output control seeds reject malformed values', () {
      const snapshot = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 0.99,
        latencyOffsetFrames: 0,
      );
      final valid = snapshot.toJson();
      for (final mask in <Object?>[null, -1, 0.5, 1.0, '3', 0x100000000]) {
        expect(
          () => PerformanceArmSnapshot.fromJson({
            ...valid,
            'outputEnabledMask': mask,
          }),
          throwsFormatException,
          reason: 'output enabled mask $mask',
        );
      }
      for (final level in <Object?>[null, -0.1, 1.1, double.nan, '0.5']) {
        expect(
          () =>
              PerformanceArmSnapshot.fromJson({...valid, 'outputLevel': level}),
          throwsFormatException,
          reason: 'output level $level',
        );
      }
      for (final mute in <Object?>[null, 1, 'false']) {
        expect(
          () =>
              PerformanceArmSnapshot.fromJson({...valid, 'outputMuted': mute}),
          throwsFormatException,
        );
      }
      expect(
        PerformanceArmSnapshot.fromJson({...valid, 'outputEnabledMask': 0})
            .outputEnabledMask,
        0,
      );
    });

    test('round-trips the BUS stages with disabled entries and disabled chain '
        'flags (R20/R3)', () {
      final snapshot = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 0.99,
        latencyOffsetFrames: 0,
        tracks: [
          PerformanceTrackSnapshot(
            channel: 0,
            state: TrackState.playing,
            volume: 1,
            muted: false,
            multiple: 1,
            lanes: [
              PerformanceLaneSnapshot(
                lane: 0,
                lengthFrames: 480,
                deferred: false,
                // A chain-disabled lane with an individually-disabled entry:
                // both bits must survive so a replay seeds bypass state.
                chainEnabled: false,
                effects: [
                  EffectSnapshot(
                    BuiltInEffect(
                      type: TrackEffectType.delay,
                      enabled: false,
                      slotId: 'ab-1',
                    ).toJson(),
                  ),
                ],
              ),
            ],
          ),
        ],
        trackChains: [
          PerformanceTrackChain(
            channel: 0,
            chainEnabled: false,
            effects: [
              EffectSnapshot(
                BuiltInEffect(
                  type: TrackEffectType.reverb,
                  slotId: 'ab-2',
                ).toJson(),
              ),
            ],
          ),
          const PerformanceTrackChain(channel: 1),
        ],
        outputEffects: [
          EffectSnapshot(
            BuiltInEffect(
              type: TrackEffectType.filter,
              enabled: false,
            ).toJson(),
          ),
        ],
        outputChainEnabled: false,
      );

      final decoded = PerformanceArmSnapshot.fromJson(snapshot.toJson());

      final lane = decoded.tracks.single.lanes.single;
      expect(lane.chainEnabled, isFalse);
      final laneFx =
          TrackEffect.fromJson(lane.effects.single.toJson()) as BuiltInEffect;
      expect(laneFx.enabled, isFalse);
      // Slot ids ride the entries, so a replay can address the same slot.
      expect(laneFx.slotId, 'ab-1');
      expect(decoded.trackChains, hasLength(2));
      expect(decoded.trackChains[0].channel, 0);
      expect(decoded.trackChains[0].chainEnabled, isFalse);
      final busFx = TrackEffect.fromJson(
        decoded.trackChains[0].effects.single.toJson(),
      ) as BuiltInEffect;
      expect(busFx.typeCode, TrackEffectType.reverb.code);
      expect(busFx.slotId, 'ab-2');
      // A track that is only in the list because it exists reads as dry +
      // engaged.
      expect(decoded.trackChains[1].effects, isEmpty);
      expect(decoded.trackChains[1].chainEnabled, isTrue);
      expect(
        (TrackEffect.fromJson(
          decoded.outputEffects.single.toJson(),
        ) as BuiltInEffect).enabled,
        isFalse,
      );
      expect(decoded.outputChainEnabled, isFalse);
    });

    test('a LEGACY arm snapshot (no fxStagesVersion marker) still parses, with '
        'the bus stages empty and every chain enabled (R20)', () {
      final legacy = <String, dynamic>{
        'clockFrame': 10,
        'masterLenFrames': 480,
        'masterGain': 1.0,
        'limiterOn': false,
        'limiterCeiling': 0.99,
        'latencyOffsetFrames': 0,
        'followOutput': false,
        'captureMask': 3,
        'tracks': [
          {
            'channel': 0,
            'state': 'playing',
            'volume': 1.0,
            'muted': false,
            'multiple': 1,
            'lanes': [
              {
                'lane': 0,
                'lenFrames': 480,
                'deferred': false,
                'pcmRef': 'loops/track0-lane0.wav',
                'effects': [
                  {'type': TrackEffectType.reverb.code},
                ],
              },
            ],
          },
        ],
        'monitors': [
          {
            'input': 0,
            'enabled': true,
            'outputMask': 3,
            'volume': 1.0,
            'muted': false,
            'effects': <Map<String, dynamic>>[],
          },
        ],
      };

      final decoded = PerformanceArmSnapshot.fromJson(legacy);

      expect(
        decoded.fxStagesVersion,
        PerformanceArmSnapshot.legacyFxStagesVersion,
      );
      expect(decoded.trackChains, isEmpty);
      expect(decoded.outputEffects, isEmpty);
      expect(decoded.outputChainEnabled, isTrue);
      // No tempo field either (#281): a pre-field capture reads back the
      // 0-as-unset sentinel — the exporter's cue that there is no tempo
      // evidence here, same as a capture that never set one.
      expect(decoded.tempoBpm, 0);
      // Everything the legacy schema DID describe is intact, defaulted to
      // audible — the pre-FX-v3 world had no other possibility.
      final lane = decoded.tracks.single.lanes.single;
      expect(lane.chainEnabled, isTrue);
      final laneFx =
          TrackEffect.fromJson(lane.effects.single.toJson()) as BuiltInEffect;
      expect(laneFx.enabled, isTrue);
      expect(laneFx.slotId, isNull);
    });

    test('stores the arm-time tempo verbatim — 0 = unset, session-manifest '
        'parity — and reads an absent key back as 0 (#281)', () {
      const withTempo = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 0.99,
        latencyOffsetFrames: 0,
        tempoBpm: 87.5,
      );
      expect(withTempo.toJson()['tempoBpm'], 87.5);
      expect(
        PerformanceArmSnapshot.fromJson(withTempo.toJson()).tempoBpm,
        87.5,
      );

      // Unset is a literal 0, written verbatim like Session.tempoBpm —
      // readers guard with `> 0`, so 0 and a pre-field absent key resolve
      // identically (no tempo evidence).
      const noTempo = PerformanceArmSnapshot(
        masterGain: 1,
        limiterEnabled: false,
        limiterCeiling: 0.99,
        latencyOffsetFrames: 0,
      );
      expect(noTempo.toJson()['tempoBpm'], 0);
      expect(PerformanceArmSnapshot.fromJson(noTempo.toJson()).tempoBpm, 0);
    });

    test(
      'omits the bus fields and every engaged flag when at their defaults',
      () {
        const snapshot = PerformanceArmSnapshot(
          masterGain: 1,
          limiterEnabled: false,
          limiterCeiling: 0.99,
          latencyOffsetFrames: 0,
        );

        final json = snapshot.toJson();

        expect(json.containsKey('trackChains'), isFalse);
        expect(json.containsKey('outputEffects'), isFalse);
        expect(json.containsKey('outputChainEnabled'), isFalse);
        // …but the marker itself is always written, or a current snapshot
        // with no bus FX would be indistinguishable from a legacy one.
        expect(
          json['fxStagesVersion'],
          PerformanceArmSnapshot.currentFxStagesVersion,
        );
      },
    );
  });

  group('an arm snapshot written before capture destinations (#1853)', () {
    /// The console's September files, byte for byte: the manifests of the
    /// 17 finished takes, and the two recovered takes' `arm-snapshot.json`.
    List<File> fixtures(String suffix) => [
      for (final e in Directory('test/fixtures/september').listSync())
        if (e is File && e.path.endsWith(suffix)) e,
    ]..sort((a, b) => a.path.compareTo(b.path));
    Map<String, dynamic> decode(File f) =>
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    const stereo = {
      'master_channels': 2,
      'captured_inputs': [0, 1],
    };

    test('every finished September take on the console reads, on bus 0 '
        'with followOutput false and captureMask 3, and keeps its own '
        'values', () {
      final takes = fixtures('.performance.json');
      expect(takes, hasLength(17));
      for (final file in takes) {
        final json = decode(file);
        final september = json['armSnapshot'] as Map<String, dynamic>;
        expect(
          PerformanceArmSnapshot.writtenBeforeDestinations(september),
          isTrue,
          reason: file.path,
        );
        final arm = PerformanceManifest.fromJson(json).armSnapshot!;
        expect(arm.followOutput, isFalse, reason: file.path);
        expect(arm.captureBus, 0, reason: file.path);
        expect(arm.captureMask, 3, reason: file.path);
        expect(arm.tempoBpm, september['tempoBpm'], reason: file.path);
        expect(arm.masterGain, september['masterGain'], reason: file.path);
        expect(
          arm.tracks,
          hasLength((september['tracks'] as List).length),
          reason: file.path,
        );
        // Written back in the current shape, which reads the same.
        final written = arm.toJson();
        expect(written, {
          ...september,
          'tracks': [for (final t in arm.tracks) t.toJson()],
          'followOutput': false,
          'captureMask': 3,
          'outputEnabledMask': 0xFFFFFFFF,
        }, reason: file.path);
        expect(
          PerformanceArmSnapshot.fromJson(written).toJson(),
          written,
          reason: file.path,
        );
      }
    });

    test("the two recovered takes' arm-snapshot.json read with their "
        "sidecar's stereo layout", () {
      final files = fixtures('.arm-snapshot.json');
      expect(files, hasLength(2));
      final tempos = [
        for (final f in files)
          PerformanceArmSnapshot.fromJson(
            decode(f),
            channelLayout: stereo,
          ).tempoBpm,
      ];
      expect(tempos, [300, 90]);
    });

    test('needs a sidecar that says the master was captured in stereo', () {
      final september = decode(fixtures('.arm-snapshot.json').first);
      for (final layout in <Object?>[
        null,
        'stereo',
        <String, dynamic>{},
        {'master_channels': 1, 'captured_inputs': <int>[]},
        {'master_channels': 2.5},
      ]) {
        expect(
          () =>
              PerformanceArmSnapshot.fromJson(september, channelLayout: layout),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('stereo master'),
            ),
          ),
          reason: '$layout',
        );
      }
      expect(
        () => PerformanceManifest.fromJson({
          'sample_rate': 96000,
          'channel_layout': const {'master_channels': 1},
          'armSnapshot': september,
          'finalized': true,
        }),
        throwsFormatException,
      );
    });

    test('is only the shape those builds wrote: anything else without a '
        'capture policy or mask is refused', () {
      final september = decode(fixtures('.arm-snapshot.json').first);
      final variants = <String, Map<String, dynamic>>{
        'a master chain': {...september, 'masterEffects': <Object>[]},
        'a bypassed master chain': {...september, 'masterChainEnabled': false},
        'no FX stages marker': {...september}..remove('fxStagesVersion'),
        'another FX stages version': {...september, 'fxStagesVersion': 2},
        'a capture bus': {...september, 'captureBus': 0},
        'an output level': {...september, 'outputLevel': 1.0},
        'an enabled-output mask': {
          ...september,
          'outputEnabledMask': 0xFFFFFFFF,
        },
        'input names': {...september, 'inputs': <Object>[]},
        'a policy without a mask': {...september, 'followOutput': false},
        'a mask without a policy': {...september, 'captureMask': 3},
      };
      for (final MapEntry(key: what, value: json) in variants.entries) {
        expect(
          PerformanceArmSnapshot.writtenBeforeDestinations(json),
          isFalse,
          reason: what,
        );
        expect(
          () => PerformanceArmSnapshot.fromJson(json, channelLayout: stereo),
          throwsFormatException,
          reason: what,
        );
      }
    });
  });

  group('PerformanceTrackChain', () {
    test('round-trips through JSON, omitting the engaged flag', () {
      final chain = PerformanceTrackChain(
        channel: 3,
        effects: [
          EffectSnapshot(BuiltInEffect(type: TrackEffectType.drive).toJson()),
        ],
      );

      final json = chain.toJson();
      expect(json.containsKey('chainEnabled'), isFalse);

      final decoded = PerformanceTrackChain.fromJson(json);
      expect(decoded.channel, 3);
      expect(decoded.chainEnabled, isTrue);
      expect(
        TrackEffect.fromJson(decoded.effects.single.toJson()).typeCode,
        TrackEffectType.drive.code,
      );
    });
  });

  group('PerformanceDisarmSnapshot', () {
    test('round-trips through JSON', () {
      const snapshot = PerformanceDisarmSnapshot(
        tempoBpm: 132,
        tracks: [
          PerformanceTrackSnapshot(
            channel: 3,
            state: TrackState.stopped,
            volume: 1,
            muted: false,
            multiple: 1,
          ),
        ],
        chains: [
          PerformanceEndChain(channel: 3, lane: 1, input: 2),
          PerformanceEndChain(channel: 3),
        ],
      );
      final decoded = PerformanceDisarmSnapshot.fromJson(snapshot.toJson());
      expect(decoded.tracks.single.channel, 3);
      expect(
        [for (final c in decoded.chains) (c.channel, c.lane, c.input)],
        [(3, 1, 2), (3, null, null)],
      );
      // The authoritative export tempo (#281) — the arm-time read can
      // predate D6's lock engaging, this one cannot.
      expect(decoded.tempoBpm, 132);
    });

    test('reads a pre-#281 snapshot (no tempoBpm key) back as 0-as-unset', () {
      final decoded = PerformanceDisarmSnapshot.fromJson(const {
        'tracks': <dynamic>[],
      });
      expect(decoded.tempoBpm, 0);
      expect(decoded.chains, isEmpty);
    });
  });

  group('PerformanceLayerEntry', () {
    test('parses a part-5 native layer-manifest entry', () {
      final entry = PerformanceLayerEntry.fromJson(const {
        'channel': 1,
        'slot': 4,
        'generation': 2,
        'frame': 4800,
        'frame_count': 480,
        'lane_count': 1,
        'filename': 'layer-1-4800-4.pcm',
      });
      expect(entry.channel, 1);
      expect(entry.slot, 4);
      expect(entry.generation, 2);
      expect(entry.frame, 4800);
      expect(entry.frameCount, 480);
      expect(entry.laneCount, 1);
      expect(entry.filename, 'layer-1-4800-4.pcm');
    });
  });

  group('PerformanceManifest', () {
    test('preserves native fields verbatim while adding its own', () {
      final native = <String, dynamic>{
        'sample_rate': 48000,
        'capture_frames': 96000,
        'overrun_count': 2,
        'overrun_gaps': [
          {'frame': 10, 'duration_frames': 5},
        ],
        'layers': [
          {
            'channel': 0,
            'slot': 1,
            'generation': 0,
            'frame': 480,
            'frame_count': 480,
            'lane_count': 1,
            'filename': 'layer-0-480-1.pcm',
          },
        ],
        'channel_layout': {
          'master_channels': 2,
          'captured_inputs': [0],
        },
      };
      final manifest = PerformanceManifest(
        slug: 'perf-20260706-143015',
        finalized: true,
        native: native,
      );
      final json = manifest.toJson();
      expect(json['sample_rate'], 48000);
      expect(json['overrun_gaps'], native['overrun_gaps']);
      expect(json['slug'], 'perf-20260706-143015');
      expect(json['finalized'], isTrue);

      final decoded = PerformanceManifest.fromJson(json);
      expect(decoded.sampleRate, 48000);
      expect(decoded.captureFrames, 96000);
      expect(decoded.overrunCount, 2);
      expect(decoded.layers, hasLength(1));
      expect(decoded.layers.single.filename, 'layer-0-480-1.pcm');
      expect(decoded.slug, 'perf-20260706-143015');
      expect(decoded.finalized, isTrue);
      expect(decoded.armSnapshot, isNull);
      expect(decoded.disarmSnapshot, isNull);
    });

    test('zeroFilledFrames reads the native field when present', () {
      // #710: a take can carry silence the drain wrote while the ring never
      // overran, so this must not be inferred from overrun_count.
      const manifest = PerformanceManifest(
        slug: 's',
        finalized: true,
        native: {'overrun_count': 0, 'zero_filled_frames': 192},
      );
      expect(manifest.overrunCount, 0);
      expect(manifest.zeroFilledFrames, 192);
    });

    test('stoppedEarly reflects the native field when present', () {
      const manifest = PerformanceManifest(
        slug: 's',
        finalized: true,
        native: {'stopped_early': 'disk_full'},
      );
      expect(manifest.stoppedEarly, 'disk_full');
    });

    test('defaults native-derived fields when absent', () {
      const manifest = PerformanceManifest(
        slug: 's',
        finalized: false,
        native: {},
      );
      expect(manifest.sampleRate, 0);
      expect(manifest.captureFrames, 0);
      expect(manifest.overrunCount, 0);
      expect(manifest.zeroFilledFrames, 0);
      expect(manifest.stoppedEarly, isNull);
      expect(manifest.layers, isEmpty);
    });
  });
}
