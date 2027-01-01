import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';

import 'helpers/fake_session_engine.dart';

/// Real bundles written by each schema's own save path (#1196); see
/// `fixtures/generators/` for the code and commit that wrote each one.
const _fixtures = 'test/fixtures/sessions';

/// Schema 27's note (SEG-203).
const _rhythmNote = 'rhythmTracks: the tracks that played under the others';

/// What every schema before 28 (SEG-192) leaves: one pass on every track.
const _fadePassNotes = [
  'defaultFadePasses: defaulted',
  'trackFadePassOverrides: defaulted',
];

/// What every schema before 31 (SEG-306) leaves: Quantize off.
const _quantizeNotes = [
  'defaultLoopQuantize: defaulted',
  'trackLoopQuantizeOverrides: defaulted',
  'loopQuantizeBypass: defaulted',
];

/// The settings [_quantizeNotes] stand for.
const _quantizeOff = <String, dynamic>{
  'defaultLoopQuantize': {'note': 'off', 'amount': 100},
  'trackLoopQuantizeOverrides': <String, dynamic>{},
  'loopQuantizeBypass': false,
};

/// What every schema before 33 (SEG-308) leaves of its three instruments: none
/// is a layer.
final List<String> _layerNotes = [
  for (var slot = 0; slot < 3; slot++)
    'instruments[$slot].midi.layer: defaulted',
];

/// The player's settings at open time: what a conversion keeps for the
/// settings master held as global preferences.
const _live = SessionSettings(
  syncTempo: false,
  recDub: true,
  autoRecord: true,
  recordTiming: RecordTiming.loopStart,
  trackRecordTimingOverrides: {3: RecordTiming.bar},
  defaultFollowTempo: false,
  trackFollowTempoOverrides: {2: true},
  defaultPitchMode: PitchMode.followsSpeed,
  trackPitchModeOverrides: {4: PitchMode.unchanged},
  defaultLoopQuantize: LoopQuantize(LoopQuantizeNote.eighth),
  trackLoopQuantizeOverrides: {1: LoopQuantize(LoopQuantizeNote.quarter)},
);

void main() {
  late Directory tempDir;

  setUp(() => tempDir = Directory.systemTemp.createTempSync('segno_convert'));
  tearDown(() => tempDir.deleteSync(recursive: true));

  SessionRepository repo() => SessionRepository(
    guards: GuardRegistry(),
    engine: FakeSessionEngine(),
    clearPollInterval: Duration.zero,
    clearPollAttempts: 4,
    syncDirectory: (_) {},
  );

  /// Copies fixture [name] into a fresh bundle directory.
  String copyFixture(String name) {
    final to = Directory('${tempDir.path}/$name')..createSync();
    final from = '$_fixtures/$name';
    for (final entry in Directory(from).listSync(recursive: true)) {
      final copy = '${to.path}${entry.path.substring(from.length)}';
      if (entry is File) {
        File(copy).parent.createSync(recursive: true);
        entry.copySync(copy);
      }
    }
    return to.path;
  }

  /// Every file of [dir] by name, byte for byte.
  Map<String, List<int>> snapshotOf(String dir) => {
    for (final file in Directory(
      dir,
    ).listSync(recursive: true).whereType<File>())
      file.path.substring(dir.length + 1): file.readAsBytesSync(),
  };

  Map<String, dynamic> manifestOf(String dir) =>
      jsonDecode(File('$dir/${Session.manifestName}').readAsStringSync())
          as Map<String, dynamic>;

  /// [manifest] with track 1 as the rhythm track (SEG-203), where the current
  /// schema writes it, Fades of one pass (SEG-192) and Quantize off
  /// (SEG-306).
  Map<String, dynamic> withRhythmTrack(Map<String, dynamic> manifest) => {
    for (final MapEntry(:key, :value) in manifest.entries) ...{
      key: value,
      if (key == 'primaryTrack') 'rhythmTracks': [0],
      if (key == 'trackFadeDurationOverrides') ...{
        'defaultFadePasses': 1.0,
        'trackFadePassOverrides': <String, dynamic>{},
      },
      if (key == 'trackPitchModeOverrides') ...{
        for (final setting in [
          'defaultLoopQuantize',
          'trackLoopQuantizeOverrides',
        ])
          setting: _quantizeOff[setting],
      },
      if (key == 'transposeBypass') 'loopQuantizeBypass': false,
    },
  };

  /// [manifest] at the recorded speed and pitch, as every schema before 26
  /// opens (#1179).
  Map<String, dynamic> atRecordedPitch(Map<String, dynamic> manifest) => {
    ...manifest,
    'tracks': [
      for (final track in manifest['tracks'] as List)
        {...track as Map<String, dynamic>, 'transposeSemitones': 0},
    ],
    'speed': 'normal',
    'transposeBypass': false,
  };

  /// The notes [atRecordedPitch] leaves, for the first [tracks] channels.
  List<String> recordedPitchNotes(int tracks) => [
    'speed: defaulted',
    'transposeBypass: defaulted',
    for (var channel = 0; channel < tracks; channel++)
      'tracks[$channel].transposeSemitones: defaulted to 0',
  ];

  /// [manifest] with no instrument a layer (SEG-308), where the current schema
  /// writes it.
  Map<String, dynamic> withoutLayers(Map<String, dynamic> manifest) {
    final instruments = manifest['instruments'] as Map<String, dynamic>;
    for (final definition in instruments['definitions'] as List) {
      final midi = (definition as Map)['midi'] as Map<String, dynamic>;
      definition['midi'] = {
        'enabled': midi['enabled'],
        'layer': false,
        ...midi,
      };
    }
    return manifest;
  }

  /// [original] as the current schema opens it: every instrument's buttons
  /// play C3, the session carries no pedal map (SEG-197), and it plays at the
  /// recorded speed and pitch.
  Map<String, dynamic> withButtonNotes(Map<String, dynamic> original) {
    final converted = jsonDecode(jsonEncode(original)) as Map<String, dynamic>
      ..remove('pedalBindings');
    converted['version'] = Session.formatVersion;
    final instruments = converted['instruments'] as Map<String, dynamic>;
    for (final definition in instruments['definitions'] as List) {
      (definition as Map)['buttonNotes'] = [60];
    }
    withoutLayers(converted);
    return withRhythmTrack(atRecordedPitch(converted));
  }

  test('every schema from the oldest convertible one has exactly one step '
      'up to the current schema', () {
    // A schema bump adds its step to `sessionMigrationSteps`
    // (lib/src/session_migration.dart); this fails until it does.
    for (
      var version = oldestConvertibleSessionVersion;
      version < Session.formatVersion;
      version++
    ) {
      expect(
        sessionMigrationSteps,
        contains(version),
        reason: 'no conversion step from schema $version to ${version + 1}',
      );
    }
    expect(sessionMigrationSteps.keys.toSet(), {
      for (
        var version = oldestConvertibleSessionVersion;
        version < Session.formatVersion;
        version++
      )
        version,
    });
  });

  group('a schema-7 bundle written by master', () {
    test(
      'opens with its tracks, layers, mix, FX, tempo and settings',
      () async {
        final dir = copyFixture('v7_master_full');
        final original = manifestOf(dir);

        final (:bundle, :conversion) = await repo().open(
          dir,
          liveSettings: () => _live,
        );
        final session = bundle.session;

        // Audio: every lane's layer stack, untouched.
        expect(session.baseLengthFrames, 2400);
        expect(session.tracks.map((t) => t.channel), [0, 1, 2]);
        expect(session.tracks.map((t) => t.multiple), [1, 2, 1]);
        expect(session.tracks.map((t) => t.fadeAmount), [1, 1, 1]);
        final lane01 = session.tracks[0].lanes[1];
        expect(lane01.volume, 1.5);
        expect(lane01.outputMask, 0x1);
        expect(lane01.inputChannel, 1);
        expect(lane01.undoCount, 2);
        expect(lane01.layers, hasLength(3));
        expect(lane01.pan, 0);
        expect(lane01.balance, 1);
        final lane10 = session.tracks[1].lanes.single;
        expect(lane10.volume, 0.5);
        expect(lane10.muted, isTrue);
        final lane20 = session.tracks[2].lanes.single;
        expect((lane20.undoCount, lane20.redoCount), (2, 1));
        expect((await stemsOf(bundle.laneStems))[(2, 0)], hasLength(4));
        expect((await stemsOf(bundle.laneStems))[(0, 1)]![2], hasLength(2400));

        // FX: every chain string verbatim; the Master insert, which ran on the
        // summed tracks before monitoring joined, is the All tracks chain.
        expect(
          session.laneChains.map((c) => c.encoded),
          (original['laneChains'] as List).map((c) => (c as Map)['encoded']),
        );
        expect(
          session.trackChains.single.encoded,
          _first(original['trackChains'])['encoded'],
        );
        expect(session.allTracksChain, original['masterChain']);
        expect(session.outputChains, isEmpty);
        expect(session.monitors.map((m) => m.mode), ['auto', 'on']);
        expect(session.monitors.map((m) => m.volume), [1, 0.75]);
        expect(session.monitors[1].muted, isTrue);
        expect(conversion!.changes, {
          SessionConversionChange.masterEffectsMoved,
          SessionConversionChange.monitorLevelLowered,
        });

        // Tempo and grid as saved.
        expect(session.tempoBpm, 100);
        expect(session.tempoSource, TempoSource.manual);
        expect((session.tsNum, session.tsDen), (3, 4));
        expect(session.quantizeDiv, GridDivision.bar);
        expect(session.clickMode, ClickMode.rec);
        expect(session.clickOutputMask, 0x2);
        expect(session.clickVolume, closeTo(0.8, 1e-6));
        expect(session.countInBars, 2);
        expect(session.looperMode, LooperMode.sync);
        expect(session.loopBars, 0);

        // Settings: One Shot channels are explicit Once choices; what master
        // kept global keeps the player's live value; the rest reproduce
        // master (no decay, Loop and Auto defaults, unity Fade).
        expect(session.trackOneShotOverrides, {2: true, 5: true});
        expect(session.defaultOneShot, isFalse);
        expect(session.trackLengthPresetOverrides, isEmpty);
        expect(session.defaultLengthPresetBars, 0);
        expect(session.syncTempo, isFalse);
        expect(session.recDub, isTrue);
        expect(session.autoRecord, isTrue);
        expect(session.recordTiming, RecordTiming.loopStart);
        // Master had no per-track timing; the live session's does not leak.
        expect(session.trackRecordTimingOverrides, isEmpty);
        expect(session.overdubDecay, 0);
        expect(session.trackOverdubDecayOverrides, isEmpty);
        expect(session.defaultFadeDurationMs, 4000);
        expect(session.trackFadeDurationOverrides, isEmpty);
        expect(session.trackLevels, isEmpty);
        expect(session.trackPans, isEmpty);
        expect(session.inputPans, isEmpty);
        expect(session.outputSetup, const SessionOutputSetup());

        expect(conversion.fromVersion, 7);
        expect(
          conversion.notes,
          containsAll([
            'masterChain: moved to allTracksChain',
            'trackOneShotOverrides: moved from the One Shot channels',
            'recDub: taken from the live setting',
            'monitors[0].volume: 1.5 lowered to the live-input ceiling of 1',
            'tracks[2].fadeAmount: defaulted to 1',
            'defaultFadeDurationMs: defaulted',
          ]),
        );
      },
    );

    test('opens without live settings at the current defaults', () async {
      final session = await repo().read(copyFixture('v7_master_full'));
      expect(session.session.recDub, const SessionSettings().recDub);
      expect(session.session.syncTempo, const SessionSettings().syncTempo);
    });

    test(
      'a settings-only bundle opens with its chains and Once tracks',
      () async {
        final (:bundle, :conversion) = await repo().open(
          copyFixture('v7_master_empty'),
        );
        expect(bundle.session.tracks, isEmpty);
        expect(bundle.session.laneChains.single.channel, 3);
        expect(bundle.session.monitors.single.mode, 'on');
        expect(bundle.session.trackOneShotOverrides, {4: true});
        expect(bundle.session.allTracksChain, '');
        expect(conversion!.notes, contains('allTracksChain: defaulted'));
      },
    );
  });

  group('each intermediate schema written by its own commit', () {
    // Schemas 8 and 9 were written by two histories, the September slices
    // and the October 1 reconstruction; each has its own fixture.
    for (final (name, version, outputBus) in const [
      ('v8_slices_be987759d', 8, 0),
      ('v8_trunk_a0a54e57e', 8, 0),
      ('v9_slices_95dcea0d8', 9, 1),
      ('v9_trunk_623a5a7ba', 9, 1),
      ('v10_trunk_a921bd9a9', 10, 1),
      ('v11_trunk_5c163d11f', 11, 1),
      ('v12_peel_097e1ef68', 12, 1),
    ]) {
      test('$name opens with its saved values', () async {
        final dir = copyFixture(name);
        final original = manifestOf(dir);
        final (:bundle, :conversion) = await repo().open(
          dir,
          liveSettings: () => _live,
        );
        final session = bundle.session;
        expect(conversion!.fromVersion, version);
        // Schema 12's fixture adds a fourth track holding a Peel entry.
        expect(session.tracks.map((t) => t.multiple).take(3), [1, 2, 1]);
        expect(session.tracks[1].lanes[1].pan, 0.5);
        expect(session.tracks[1].lanes[1].balance, 0.75);
        expect(session.tracks[2].lanes.single.redoCount, 1);
        expect(session.trackPans, {1: -0.25});
        expect(session.trackLengthPresetOverrides, {1: 2});
        expect(session.trackOneShotOverrides, {2: true, 5: true});
        expect(session.defaultLengthPresetBars, 4);
        expect(session.outputSetup.mono, {1: true});
        expect(session.tempoBpm, 100);
        expect(session.tsNum, 3);
        expect(session.primaryTrack, 0);
        // The saved bus chain lands on its destination: the schema-8 Master
        // insert was output bus 0's chain.
        expect(session.outputChains.single.bus, outputBus);
        expect(
          session.outputChains.single.encoded,
          original['masterChain'] ??
              _first(original['outputChains'])['encoded'],
        );
        expect(session.monitors.map((m) => m.mode), ['auto', 'on']);
        expect(session.monitors[0].volume, lessThanOrEqualTo(1));
        expect(session.defaultFadeDurationMs, version >= 10 ? 6000 : 4000);
        // No schema before 13 saved a direction: every track comes back
        // forward, as it always recalled.
        expect(session.tracks.map((t) => t.reversed), everyElement(isFalse));
        expect(
          conversion.notes,
          contains('tracks[0].reversed: defaulted to forward'),
        );
        expect(
          session.tracks[0].lanes.single.history.entries.map((e) => e.kind),
          [HistoryKind.layer, HistoryKind.layer],
        );
        if (!name.contains('slices')) {
          // Saved explicitly from schema 8 on; the slices kept them global.
          expect(session.recDub, isTrue);
          expect(session.syncTempo, isFalse);
          expect(session.overdubDecay, 20);
        } else {
          // The slices saved record timing but kept the rest global.
          expect(session.recordTiming, RecordTiming.immediately);
          expect(session.recDub, _live.recDub);
        }
      });
    }

    test('schema 13 opens with its beats counted from its bars and every '
        'direction kept (#1168)', () async {
      final dir = copyFixture('v13_reverse_576826cfa');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 13);
      final session = bundle.session;
      expect(session.loopBars, original['loopBars']);
      expect(
        session.loopBeats,
        (original['loopBars'] as int) * (original['tsNum'] as int),
      );
      expect(
        conversion.notes,
        contains('loopBeats: counted from 0 bars of 3 beats'),
      );
      expect(session.tracks.map((t) => t.reversed), [
        false,
        true,
        false,
        false,
      ]);
      // Every older grid was whole bars: 2 bars of 3/4 are 6 beats.
      final barred = jsonEncode({...original, 'loopBars': 2});
      expect(decodeSessionManifest(barred).session.loopBeats, 6);
    });

    test('v13_reverse_576826cfa keeps the live backing setup and click pan '
        '(schema 15, #1200)', () async {
      const item = SessionBackingItem(
        digest:
            'sha256:0123456789abcdef0123456789abcdef'
            '0123456789abcdef0123456789abcdef',
        name: 'Evening lights.wav',
      );
      const live = SessionSettings(
        backing: SessionBacking(
          prepared: [item],
          loaded: item,
          endMode: BackingEnd.repeat,
          level: 0.6,
          pan: 0.2,
          outputMask: 0x3,
        ),
        clickPan: -0.5,
      );
      final (:bundle, :conversion) = await repo().open(
        copyFixture('v13_reverse_576826cfa'),
        liveSettings: () => live,
      );
      expect(conversion!.fromVersion, 13);
      expect(bundle.session.backing, live.backing);
      expect(bundle.session.clickPan, -0.5);
      expect(
        conversion.notes,
        containsAll([
          'backing: taken from the live setting',
          'clickPan: taken from the live setting',
        ]),
      );
      // Its own values are untouched.
      expect(bundle.session.tracks.map((t) => t.reversed), [
        false,
        true,
        false,
        false,
      ]);
      // Without a live player: an empty, silent backing and a centred click.
      final (bundle: plain, conversion: _) = await repo().open(
        copyFixture('v13_reverse_576826cfa'),
      );
      expect(plain.session.backing, const SessionBacking());
      expect(plain.session.clickPan, 0);
    });

    test('schema 14 opens with its length edits kept and the live backing '
        'setup filled in (#1200)', () async {
      final dir = copyFixture('v14_length_1168');
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 14);
      expect(
        conversion.notes,
        containsAll([
          'backing: taken from the live setting',
          'clickPan: taken from the live setting',
        ]),
      );
      expect(bundle.session.loopBeats, 2);
      expect(bundle.session.backing, const SessionBacking());
      expect(bundle.session.clickPan, 0);
      expect(bundle.session.tracks.last.lanes.single.history.entries, const [
        HistoryEntry(HistoryKind.length),
        HistoryEntry(HistoryKind.length, start: 2400),
      ]);
    });

    test('v13_reverse_576826cfa keeps its directions and takes the live '
        'Audio & tempo settings (#1179)', () async {
      final dir = copyFixture('v13_reverse_576826cfa');
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      final session = bundle.session;
      expect(conversion!.fromVersion, 13);
      expect(session.tracks.map((t) => t.reversed), [
        false,
        true,
        false,
        false,
      ]);
      // Global preferences before this schema: opening kept the live ones.
      expect(session.defaultFollowTempo, isFalse);
      expect(session.trackFollowTempoOverrides, {2: true});
      expect(session.defaultPitchMode, PitchMode.followsSpeed);
      expect(session.trackPitchModeOverrides, {4: PitchMode.unchanged});
      // Nothing could retime before it: the takes are on their own master.
      expect(session.recordedTempoBpm, 0);
      expect(session.recordedLengthFrames, 0);
      expect(session.tracks.map((t) => t.spanFrames), everyElement(0));
      expect(
        conversion.notes,
        containsAll([
          'defaultFollowTempo: taken from the live setting',
          'trackPitchModeOverrides: taken from the live setting',
          'recordedTempoBpm: defaulted',
          'tracks[1].spanFrames: its own master',
        ]),
      );
    });

    test('schema 15 opens with its length edits and backing kept and the '
        'live Audio & tempo settings filled in (#1179)', () async {
      final dir = copyFixture('v15_length_backing');
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 15);
      final session = bundle.session;
      expect(session.loopBeats, 2);
      expect(session.backing.endMode, BackingEnd.next);
      expect(session.clickPan, 0.4);
      expect(session.defaultFollowTempo, isFalse);
      expect(session.recordedTempoBpm, 0);
      expect(session.tracks.map((t) => t.spanFrames), everyElement(0));
      expect(
        conversion.notes,
        containsAll([
          'defaultFollowTempo: taken from the live setting',
          'recordedTempoBpm: defaulted',
          'tracks[4].spanFrames: its own master',
        ]),
      );
    });

    test('schema 16 opens with its spans kept and every take played from '
        'lap 0 (#854)', () async {
      final dir = copyFixture('v16_audio_tempo');
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 16);
      final session = bundle.session;
      expect(session.tracks.map((t) => t.spanFrames), [0, 0, 0, 2400, 2400]);
      expect(session.tracks.map((t) => t.anchorLap), everyElement(0));
      expect(
        conversion.notes,
        containsAll([
          'tracks[1].anchorLap: played from lap 0',
          'tracks[4].anchorLap: played from lap 0',
        ]),
      );
    });

    test('schema 17 opens with each take recorded from its lane input '
        '(#1678)', () async {
      final dir = copyFixture('v17_anchor');
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 17);
      for (final track in bundle.session.tracks) {
        for (final lane in track.lanes) {
          expect(lane.recordedInput, lane.inputChannel);
        }
      }
      expect(
        conversion.notes,
        containsAll([
          'tracks[1].lanes[0].recordedInput: taken from inputChannel',
          'tracks[1].lanes[1].recordedInput: taken from inputChannel',
        ]),
      );
    });

    test('schema 18 opens with no heard images and nothing filled in '
        '(#1713)', () async {
      final dir = copyFixture('v18_recorded_input');
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 18);
      // Schema 19 filled nothing in; schema 20 adds no instruments; schema
      // 23 drops the pedal map (SEG-197).
      expect(conversion.notes, [
        'instruments: defaulted',
        "pedalBindings: dropped; the console's pedal map applies",
        'trackNames: taken from the live setting',
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(bundle.session.tracks.length),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
      ]);
      expect(bundle.heardStems, isEmpty);
      for (final track in bundle.session.tracks) {
        for (final lane in track.lanes) {
          expect(lane.layers.map((l) => l.heard), everyElement(isNull));
        }
      }
    });

    test('schema 19 opens with no instruments, and its routes and monitors '
        'as they were (#1197)', () async {
      final dir = copyFixture('v19_heard');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 19);
      expect(conversion.notes, [
        'instruments: defaulted',
        "pedalBindings: dropped; the console's pedal map applies",
        'trackNames: taken from the live setting',
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(bundle.session.tracks.length),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
      ]);
      expect(bundle.session.instruments, const SessionInstruments());
      expect(conversion.manifest['instruments'], {
        'definitions': <Object>[],
        'tombstones': <Object>[],
      });
      // Nothing else changed: the converted manifest is the original with
      // the new version and the new fields, and without the pedal map
      // (SEG-197).
      expect(
        {...conversion.manifest}
          ..remove('instruments')
          ..remove('trackNames')
          ..remove('trackMonitorThrough'),
        withRhythmTrack(
          atRecordedPitch({...original, 'version': Session.formatVersion}),
        )..remove('pedalBindings'),
      );
      // And the session writes back byte for byte what schema 19 wrote,
      // apart from the version, the new fields, Later
      // tracks, which is no longer read (SEG-200), the input trims, which
      // are the console's (SEG-204), and the pedal map.
      expect(
        jsonEncode(
          bundle.session.toJson()
            ..remove('trackNames')
            ..remove('trackMonitorThrough'),
        ),
        jsonEncode(
          withRhythmTrack(
              atRecordedPitch({
                ...original,
                'version': Session.formatVersion,
                'instruments': {
                  'definitions': <Object>[],
                  'tombstones': <Object>[],
                },
              }),
            )
            ..remove('defaultMultiple')
            ..remove('inputSetup')
            ..remove('pedalBindings'),
        ),
      );
    });

    test('schema 19 drops the monitors, pans and lane routes on an '
        'instrument source, with no instrument behind them (#1197)', () async {
      final dir = copyFixture('v19_heard');
      final file = File('$dir/${Session.manifestName}');
      final written = manifestOf(dir);
      final monitors = written['monitors'] as List<dynamic>;
      final hardware = jsonDecode(jsonEncode(monitors.first)) as Map;
      written
        ..['monitors'] = [
          ...monitors,
          {...hardware, 'input': 32},
          {...hardware, 'input': 39},
        ]
        ..['inputSetup'] = {
          ...written['inputSetup'] as Map<String, dynamic>,
          'pan': {'1': 0.25, '33': -0.5},
        }
        ..['laneInputs'] = {'3.0': 1, '3.1': 34};
      file.writeAsStringSync(jsonEncode(written));

      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );

      expect(conversion!.notes, [
        'instruments: defaulted',
        'monitors: dropped those on an instrument source',
        'inputSetup.pan: dropped those on an instrument source',
        'laneInputs: dropped routes from an instrument source',
        "pedalBindings: dropped; the console's pedal map applies",
        'trackNames: taken from the live setting',
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(bundle.session.tracks.length),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
      ]);
      final session = bundle.session;
      expect(session.monitors.map((m) => m.input), [0, 1]);
      expect(session.inputPans, {1: 0.25});
      expect(session.laneInputs, {(3, 0): 1});

      // Only a pan on an instrument source: the setup has no pan left.
      final only = copyFixture('v19_heard');
      final manifest = manifestOf(only)
        ..['inputSetup'] = {
          'pan': {'33': -0.5},
        };
      File('$only/${Session.manifestName}')
          .writeAsStringSync(jsonEncode(manifest));
      final opened = await repo().open(only, liveSettings: () => _live);
      expect(opened.conversion!.manifest.containsKey('inputSetup'), isFalse);
      expect(opened.bundle.session.inputPans, isEmpty);
    });

    test('schema 20 opens with its instruments as they were: every one '
        'played a patch, which keeps its keys (SEG-109)', () async {
      final dir = copyFixture('v20_instruments');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 20);
      final definitions = bundle.session.instruments.definitions;
      expect(definitions.map((i) => i.sound), const [
        SessionPatchSound(soundId: 'synth-bass', params: [30, 55, 70]),
        SessionPatchSound(soundId: 'pad', params: [42, 60, 72]),
      ]);
      // It writes back byte for byte what schema 20 wrote, but the version,
      // the button notes schema 22 added (#1197), Later tracks, which is no
      // longer read (SEG-200), the pedal map schema 23 dropped (SEG-197) and
      // the track names schema 24 added (SEG-252) and the setting schema 25
      // added (SEG-125).
      expect(
        jsonEncode(
          bundle.session.toJson()
            ..remove('trackNames')
            ..remove('trackMonitorThrough'),
        ),
        jsonEncode(
          withButtonNotes(original)
            ..remove('defaultMultiple')
            ..remove('inputSetup'),
        ),
      );
    });

    test("schema 21 opens with C3 as the notes each instrument's buttons "
        'play (#1197)', () async {
      final dir = copyFixture('v21_ableton');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 21);
      expect(
        {...conversion.manifest}
          ..remove('trackNames')
          ..remove('trackMonitorThrough'),
        withButtonNotes(original),
      );
      expect(conversion.changes, isEmpty);
      expect(conversion.notes, [
        for (var slot = 0; slot < 3; slot++)
          'instruments[$slot].buttonNotes: defaulted',
        "pedalBindings: dropped; the console's pedal map applies",
        'trackNames: taken from the live setting',
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(bundle.session.tracks.length),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.instruments.definitions.map((i) => i.buttonNotes), [
        [60],
        [60],
        [60],
      ]);
    });

    test('schema 22 opens with its pedal map dropped, not applied: the '
        "console's map is the only one (SEG-197)", () async {
      final dir = copyFixture('v22_button_notes');
      final original = manifestOf(dir);
      expect(original['pedalBindings'], isNotEmpty);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 22);
      expect(
        conversion.manifest,
        withRhythmTrack(atRecordedPitch(withoutLayers(original)))
          ..remove('pedalBindings')
          ..['trackNames'] = <String, dynamic>{}
          ..['trackMonitorThrough'] = <String, dynamic>{}
          ..['version'] = Session.formatVersion,
      );
      expect(conversion.changes, isEmpty);
      expect(conversion.notes, [
        "pedalBindings: dropped; the console's pedal map applies",
        'trackNames: taken from the live setting',
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(bundle.session.tracks.length),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.toJson(), isNot(contains('pedalBindings')));
    });

    test("schema 23 opens with the console's track names, and is otherwise "
        'what the same rig saved with them reads as (SEG-252)', () async {
      final dir = copyFixture('v23_console_pedals');
      final original = manifestOf(dir);
      const names = {0: 'Guitar', 4: 'Coro 2'};
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => const SessionSettings(trackNames: names),
      );
      expect(conversion!.fromVersion, 23);
      expect(conversion.manifest, <String, dynamic>{
        ...withRhythmTrack(atRecordedPitch(withoutLayers(original))),
        'trackNames': {'0': 'Guitar', '4': 'Coro 2'},
        'trackMonitorThrough': <String, dynamic>{},
        'version': Session.formatVersion,
      });
      expect(conversion.changes, isEmpty);
      expect(conversion.notes, [
        'trackNames: taken from the live setting',
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(bundle.session.tracks.length),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.trackNames, names);
      final current = await repo().read(copyFixture('v24_track_names'));
      expect(bundle.session, current.session);
    });

    test('schema 26 opens with the rhythm track it played with, and nothing '
        'else changes (SEG-203)', () async {
      final dir = copyFixture('v26_speed_transpose');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 26);
      expect(conversion.manifest, <String, dynamic>{
        ...withoutLayers(original),
        'version': Session.formatVersion,
        'rhythmTracks': [0],
        'defaultFadePasses': 1.0,
        'trackFadePassOverrides': <String, dynamic>{},
        ..._quantizeOff,
      });
      expect(conversion.changes, isEmpty);
      expect(conversion.notes, [
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.rhythmTracks, {0});
    });

    test('an older session keeps the tracks that played under the others as '
        'its rhythm tracks (SEG-203)', () {
      Set<int> opened(void Function(Map<String, dynamic>) edit) {
        final manifest = manifestOf(copyFixture('v23_console_pedals'));
        edit(manifest);
        return decodeSessionManifest(jsonEncode(manifest)).session.rhythmTracks;
      }

      Map<String, dynamic> band(Map<String, dynamic> m, int primary) => m
        ..['looperMode'] = 'band'
        ..['primaryTrack'] = primary;
      // Recorded on a loop of 1200 and retimed to 2400: track 4's take is one
      // of the later loops, and track 1's is two of the earlier ones.
      expect(opened((m) => band(m, 3)), {3});
      expect(opened((m) => band(m, 0)), {0, 1, 2, 3, 4});
      // The same takes on one loop of 2400, never retimed.
      Map<String, dynamic> steady(Map<String, dynamic> m, int primary) {
        for (final track in m['tracks'] as List) {
          (track as Map)['spanFrames'] = 0;
        }
        return band(m, primary)
          ..['recordedTempoBpm'] = 0
          ..['recordedLengthFrames'] = 0;
      }

      // The crowned track, one loop long.
      expect(opened((m) => steady(m, 2)), {2});
      // No crown saved: the engine crowns the lowest recorded track.
      expect(opened((m) => steady(m, -1)), {0});
      // Two loops long, or empty: every take played together.
      expect(opened((m) => steady(m, 1)), {0, 1, 2, 3, 4});
      expect(opened((m) => steady(m, 6)), {0, 1, 2, 3, 4, 6});
      // Outside Band no track waits for another.
      expect(opened((m) => m['primaryTrack'] = 1), {1});
      expect(
        opened(
          (m) => band(m, -1)
            ..['tracks'] = <Object>[]
            ..['baseLengthFrames'] = 0,
        ),
        {0},
      );
    });

    test("schema 24 opens with its own names, and no track's effects heard on "
        'its inputs (SEG-125)', () async {
      final dir = copyFixture('v24_track_names');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => const SessionSettings(trackNames: {1: 'Console'}),
      );
      expect(conversion!.fromVersion, 24);
      expect(conversion.manifest, <String, dynamic>{
        ...withRhythmTrack(atRecordedPitch(withoutLayers(original))),
        'trackMonitorThrough': <String, dynamic>{},
        'version': Session.formatVersion,
      });
      expect(conversion.changes, isEmpty);
      expect(conversion.notes, [
        'trackMonitorThrough: defaulted',
        ...recordedPitchNotes(5),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.trackNames, {0: 'Guitar', 4: 'Coro 2'});
      expect(bundle.session.trackMonitorThrough, isEmpty);
      // Everything else is what the same rig saved with the setting reads as,
      // less the input trims (SEG-204).
      final current = manifestOf(copyFixture('v25_monitor_through'));
      expect(
        bundle.session.toJson(),
        {
          ...withRhythmTrack(atRecordedPitch(withoutLayers(current))),
          'trackMonitorThrough': <String, dynamic>{},
          'version': Session.formatVersion,
        }..remove('inputSetup'),
      );
    });

    test('schema 25 opens at the recorded speed and pitch, as it always '
        'played (#1179)', () async {
      final dir = copyFixture('v25_monitor_through');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 25);
      expect(
        conversion.manifest,
        withRhythmTrack(
          atRecordedPitch({
            ...withoutLayers(original),
            'version': Session.formatVersion,
          }),
        ),
      );
      expect(conversion.changes, isEmpty);
      expect(conversion.notes, [
        ...recordedPitchNotes(5),
        _rhythmNote,
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.speed, SpeedFactor.normal);
      expect(bundle.session.transposeBypass, isFalse);
      expect(
        bundle.session.tracks.map((t) => t.transposeSemitones),
        everyElement(0),
      );
    });

    test('schema 27 opens with its Fade seconds and one pass on every track '
        '(SEG-192)', () async {
      final (:bundle, :conversion) = await repo().open(
        copyFixture('v27_rhythm_tracks'),
      );
      expect(conversion!.fromVersion, 27);
      expect(conversion.notes, [
        ..._fadePassNotes,
        ..._quantizeNotes,
        ..._layerNotes,
      ]);
      expect(bundle.session.defaultFadeDurationMs, 6000);
      expect(bundle.session.trackFadeDurationOverrides, {1: 2500});
      expect(bundle.session.defaultFadePasses, 1);
      expect(bundle.session.trackFadePassOverrides, isEmpty);
    });

    test(
      "schema 28 opens with its device's sound as saved (SEG-109)",
      () async {
        final dir = copyFixture('v28_fade_passes');
        final original = manifestOf(dir);
        final (:bundle, :conversion) = await repo().open(dir);
        expect(conversion!.fromVersion, 28);
        expect(conversion.manifest, {
          ...withoutLayers(original),
          ..._quantizeOff,
          'version': Session.formatVersion,
        });
        expect(conversion.notes, [..._quantizeNotes, ..._layerNotes]);
        final sound =
            bundle.session.instruments.definitions[2].sound
                as SessionAbletonSound;
        expect(sound.wavetables, isEmpty);
        expect(sound.zones, isEmpty);
        expect(sound.effects, isEmpty);
      },
    );

    test("schema 29 opens with its rack's sound as saved (SEG-109)", () async {
      final dir = copyFixture('v29_rack_sound');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 29);
      expect(conversion.manifest, {
        ...withoutLayers(original),
        ..._quantizeOff,
        'version': Session.formatVersion,
      });
      expect(conversion.notes, [..._quantizeNotes, ..._layerNotes]);
      final sound =
          bundle.session.instruments.definitions[2].sound
              as SessionAbletonSound;
      expect(sound.effects.single.device, 'Saturator');
      expect(sound.effects.single.samples, isEmpty);
      expect(sound.chains, isEmpty);
      expect(sound.returns, isEmpty);
    });

    test('schema 30 opens with Quantize off, not the live setting '
        '(SEG-306)', () async {
      final dir = copyFixture('v30_rack_chains');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(
        dir,
        liveSettings: () => _live,
      );
      expect(conversion!.fromVersion, 30);
      expect(conversion.manifest, {
        ...withoutLayers(original),
        ..._quantizeOff,
        'version': Session.formatVersion,
      });
      expect(conversion.notes, [..._quantizeNotes, ..._layerNotes]);
      expect(bundle.session.defaultLoopQuantize, LoopQuantize.off);
      expect(bundle.session.trackLoopQuantizeOverrides, isEmpty);
      expect(bundle.session.loopQuantizeBypass, isFalse);
    });

    test("schema 31 opens with its rack's chains as saved (SEG-109)", () async {
      final dir = copyFixture('v31_loop_quantize');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 31);
      expect(conversion.manifest, {
        ...withoutLayers(original),
        'version': Session.formatVersion,
      });
      expect(conversion.notes, _layerNotes);
      final sound =
          bundle.session.instruments.definitions[2].sound
              as SessionAbletonSound;
      expect(sound.chains, hasLength(2));
      expect(sound.chains.first.noteEffects, isEmpty);
      expect(sound.chains.first.rests, const SessionChainRests());
    });

    test('schema 32 opens with none of its instruments a layer '
        '(SEG-308)', () async {
      final dir = copyFixture('v32_note_effects');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 32);
      expect(conversion.manifest, {
        ...withoutLayers(original),
        'version': Session.formatVersion,
      });
      expect(conversion.notes, _layerNotes);
      expect(
        bundle.session.instruments.definitions.map((i) => i.midi.layer),
        everyElement(isFalse),
      );
    });

    test('schema 33 opens with every layer at its own rate '
        '(SEG-288)', () async {
      final dir = copyFixture('v33_layers');
      final original = manifestOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion!.fromVersion, 33);
      expect(conversion.manifest, {
        ...original,
        'version': Session.formatVersion,
      });
      expect(conversion.notes, isEmpty);
      expect(
        [
          for (final track in bundle.session.tracks)
            for (final lane in track.lanes)
              for (final layer in lane.layers) layer.lengthFrames,
        ],
        everyElement(isNull),
      );
    });

    test('the current schema opens with no conversion', () async {
      final dir = copyFixture('v34_recorded_rates');
      final before = snapshotOf(dir);
      final (:bundle, :conversion) = await repo().open(dir);
      expect(conversion, isNull);
      expect(bundle.session, Session.fromJson(manifestOf(dir)));
      expect(bundle.session.instruments.definitions.map((i) => i.midi.layer), [
        false,
        true,
        false,
      ]);
      expect(bundle.session.rhythmTracks, {0, 2});
      expect(bundle.session.defaultFadePasses, 0.5);
      expect(bundle.session.trackFadePassOverrides, {2: 4.0});
      expect(bundle.session.tracks.map((t) => t.reversed), [
        false,
        true,
        false,
        false,
        false,
      ]);
      // A sub-bar grid of 2 beats, and a track whose length edits keep
      // their images at their own lengths.
      expect(bundle.session.loopBars, 0);
      expect(bundle.session.loopBeats, 2);
      final lane = bundle.session.tracks.last.lanes.single;
      expect(lane.history.entries, const [
        HistoryEntry(HistoryKind.length),
        HistoryEntry(HistoryKind.length, start: 2400),
      ]);
      expect(
        [
          for (final pcm in (await stemsOf(bundle.laneStems))[(4, 0)]!)
            pcm.length,
        ],
        [2400, 4800, 2400],
      );
      expect(bundle.session.trackNames, {0: 'Guitar', 4: 'Coro 2'});
      // The backing setup and the click pan (#1200).
      expect(bundle.session.backing.endMode, BackingEnd.next);
      expect(bundle.session.backing.prepared, hasLength(2));
      expect(bundle.session.backing.loaded?.name, 'Count-in.mp3');
      expect(bundle.session.clickPan, 0.4);
      // The retimed rig and the Audio & tempo settings (#1179).
      expect(bundle.session.tracks.map((t) => t.spanFrames), [
        0,
        0,
        0,
        2400,
        2400,
      ]);
      expect(bundle.session.recordedTempoBpm, 120);
      expect(bundle.session.recordedLengthFrames, 1200);
      expect(bundle.session.defaultFollowTempo, isFalse);
      // The lap each take was played on (#854).
      expect(bundle.session.tracks.map((t) => t.anchorLap), [0, 1, 0, 0, 0]);
      // The input each take was captured from, apart from the lane's
      // setting (#1678).
      final lanes = bundle.session.tracks[1].lanes;
      expect(lanes[1].inputChannel, 1);
      expect(lanes[1].recordedInput, 3);
      // Each layer's heard image, empty for the one without (#1713).
      final heard = (await stemsOf(bundle.heardStems))[(0, 0)]!;
      expect(heard, hasLength(3));
      expect(heard[0], hasLength(4800));
      expect(heard[0].take(2), [0.0625, -0.0625]);
      expect(heard[1], isEmpty);
      expect(heard[2].take(2), [0.125, -0.125]);
      expect(bundle.heardStems.keys, [(0, 0)]);
      // The instruments, and a lane and a live monitor on the pad's source
      // (#1197).
      final instruments = bundle.session.instruments;
      expect(instruments.definitions.map((i) => i.name), [
        'Bass',
        'Pad',
        'Drift bass',
      ]);
      // A Live device's sound, with the values Segno plays (SEG-109).
      expect(
        instruments.definitions[2].sound,
        const SessionAbletonSound(
          device: 'Drift',
          preset: 'Bass One',
          values: {
            'Oscillator1_Type': 4,
            'Filter_Frequency': 640,
            'Envelope1_Release': 0.25,
          },
          wavetables: ['Wavetables/Test/Ramp.wav'],
          zones: [
            SessionSampleZone(
              place: 'Samples/Test/Click.wav',
              values: {'RootKey': 60},
            ),
          ],
          effects: [
            SessionSoundEffect(
              device: 'Saturator',
              values: {'On': 1, 'PreDrive': 6},
            ),
          ],
          chains: [
            SessionSoundChain(
              sound: SessionAbletonSound(
                device: 'Drift',
                preset: 'Kick',
                values: {'Global_Volume': 0.5},
              ),
              noteEffects: [
                SessionSoundEffect(
                  device: 'MidiPitcher',
                  values: {'Pitch': -12},
                ),
              ],
              rests: SessionChainRests(pressure: 0.25, slide: 0.5),
              pad: SessionChainPad(note: 36, plays: 60, choke: 1),
              sends: [0.5],
            ),
            SessionSoundChain(
              sound: SessionAbletonSound(
                device: 'Drift',
                preset: 'Low',
                values: {},
              ),
              keys: SessionChainRange(high: 59, fadeHigh: 48),
              output: 0,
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
            ),
          ],
        ),
      );
      expect(instruments.definitions[1].midi.deviceId, isNotNull);
      expect(instruments.definitions[1].midi.remaps.single.notes, [60, 64, 67]);
      expect(instruments.definitions.map((i) => i.buttonNotes), [
        [36],
        [60, 64, 67],
        [60],
      ]);
      expect(instruments.tombstones, const [
        SessionTombstone(slot: 3, name: 'Electric keys'),
      ]);
      expect(bundle.session.laneInputs[(3, 1)], 33);
      // The tracks whose effects are heard on their inputs (SEG-125).
      expect(bundle.session.trackMonitorThrough, {
        1: MonitorThrough.armed,
        3: MonitorThrough.recording,
      });
      expect(bundle.session.monitors.last.input, 33);
      // Half speed, and each track's pitch, kept under the bypass (#1179).
      expect(bundle.session.speed, SpeedFactor.half);
      expect(bundle.session.transposeBypass, isTrue);
      // The Quantize settings, kept under their own bypass (SEG-306).
      expect(
        bundle.session.defaultLoopQuantize,
        const LoopQuantize(LoopQuantizeNote.eighth, amount: 80),
      );
      expect(bundle.session.trackLoopQuantizeOverrides, {
        1: LoopQuantize.off,
        3: const LoopQuantize(LoopQuantizeNote.eighthTriplet),
      });
      expect(bundle.session.loopQuantizeBypass, isTrue);
      expect(bundle.session.tracks.map((t) => t.transposeSemitones), [
        2,
        0,
        -12,
        0,
        0,
      ]);
      expect(snapshotOf(dir), before);
    });

    test('the current schema stays strict: a track without a direction, a '
        'span or an anchor, a grid without its beats, a manifest without '
        'its Audio & tempo settings, a lane without its recorded input, a '
        'manifest without its instruments, its speed or its bypasses, or a '
        'track without its pitch, is refused, not defaulted', () {
      for (final edit in <void Function(Map<String, dynamic>)>[
        (m) => ((m['tracks'] as List)[1] as Map).remove('reversed'),
        (m) => ((m['tracks'] as List)[1] as Map).remove('spanFrames'),
        (m) => ((m['tracks'] as List)[1] as Map).remove('anchorLap'),
        (m) => m.remove('loopBeats'),
        (m) => m.remove('defaultFollowTempo'),
        (m) => m.remove('recordedTempoBpm'),
        (m) => ((((m['tracks'] as List)[1] as Map)['lanes'] as List)[1] as Map)
            .remove('recordedInput'),
        (m) => m.remove('instruments'),
        (m) => (_first((m['instruments'] as Map)['definitions'])['midi'] as Map)
            .remove('layer'),
        (m) => m.remove('trackNames'),
        (m) => m['trackNames'] = {'8': 'Out of range'},
        (m) => m['trackNames'] = {'0': 1},
        (m) => m.remove('trackMonitorThrough'),
        (m) => m.remove('speed'),
        (m) => m.remove('transposeBypass'),
        (m) => m.remove('defaultLoopQuantize'),
        (m) => m.remove('trackLoopQuantizeOverrides'),
        (m) => m.remove('loopQuantizeBypass'),
        (m) => m.remove('rhythmTracks'),
        (m) => m.remove('defaultFadePasses'),
        (m) => m['trackFadePassOverrides'] = {'0': 3},
        (m) => ((m['tracks'] as List)[1] as Map).remove('transposeSemitones'),
      ]) {
        final manifest = manifestOf(copyFixture('v34_recorded_rates'));
        edit(manifest);
        expect(
          () => decodeSessionManifest(jsonEncode(manifest)),
          throwsA(anyOf(isFormatException, isA<TypeError>())),
        );
      }
    });
  });

  group('commitConversion', () {
    test('keeps the original beside the converted manifest, and the converted '
        'bundle reads back as the current schema', () async {
      final dir = copyFixture('v7_master_full');
      final original = File('$dir/${Session.manifestName}').readAsBytesSync();
      final repository = repo();
      final opened = await repository.open(dir, liveSettings: () => _live);

      await repository.commitConversion(dir, opened.conversion!);

      expect(File('$dir/session.v7.json').readAsBytesSync(), original);
      expect(manifestOf(dir)['version'], Session.formatVersion);
      final reopened = await repository.open(dir);
      expect(reopened.conversion, isNull);
      expect(reopened.bundle.session, opened.bundle.session);
      expect(
        Directory(dir).listSync().map((f) => f.uri.pathSegments.last),
        isNot(contains(endsWith('.tmp'))),
      );
    });

    test('never overwrites an existing backup', () async {
      final dir = copyFixture('v7_master_full');
      File('$dir/session.v7.json').writeAsStringSync('someone else');
      final repository = repo();
      final original = File('$dir/${Session.manifestName}').readAsStringSync();

      await repository.commitConversion(
        dir,
        (await repository.open(dir)).conversion!,
      );

      expect(File('$dir/session.v7.json').readAsStringSync(), 'someone else');
      expect(File('$dir/session.v7.2.json').readAsStringSync(), original);
    });

    test('reuses a backup that already holds the original', () async {
      final dir = copyFixture('v7_master_full');
      final original = File('$dir/${Session.manifestName}').readAsStringSync();
      File('$dir/session.v7.json').writeAsStringSync(original);
      final repository = repo();

      await repository.commitConversion(
        dir,
        (await repository.open(dir)).conversion!,
      );

      expect(File('$dir/session.v7.2.json').existsSync(), isFalse);
      expect(manifestOf(dir)['version'], Session.formatVersion);
    });

    test('writes nothing when the manifest changed after opening', () async {
      final dir = copyFixture('v7_master_full');
      final repository = repo();
      final conversion = (await repository.open(dir)).conversion!;
      File('$dir/${Session.manifestName}').writeAsStringSync('{"version": 7}');
      final before = snapshotOf(dir);

      await repository.commitConversion(dir, conversion);

      expect(snapshotOf(dir), before);
    });
  });

  group('a refused bundle is left byte-identical', () {
    Future<void> expectRefused(
      String dir,
      Matcher matcher, {
      FakeSessionEngine? engine,
    }) async {
      final before = snapshotOf(dir);
      final repository = SessionRepository(
        guards: GuardRegistry(),
        engine: engine ?? FakeSessionEngine(),
        syncDirectory: (_) {},
      );
      await expectLater(
        repository.open(dir, liveSettings: () => _live),
        throwsA(matcher),
      );
      expect(snapshotOf(dir), before);
    }

    void rewrite(String dir, void Function(Map<String, dynamic>) edit) {
      final manifest = manifestOf(dir);
      edit(manifest);
      File('$dir/${Session.manifestName}')
          .writeAsStringSync(jsonEncode(manifest));
    }

    test('newer than this build', () async {
      final dir = copyFixture('v19_heard');
      rewrite(dir, (m) => m['version'] = Session.formatVersion + 1);
      await expectRefused(dir, isA<SessionUnsupportedVersion>());
    });

    test('older than the oldest convertible schema', () async {
      final dir = copyFixture('v7_master_full');
      rewrite(dir, (m) => m['version'] = 0);
      await expectRefused(
        dir,
        isA<SessionUnconvertible>().having((e) => e.version, 'version', 0),
      );
    });

    test('a step that cannot convert it', () async {
      final dir = copyFixture('v7_master_full');
      rewrite(dir, (m) => m['oneShotChannels'] = 'every');
      await expectRefused(dir, isA<SessionUnconvertible>());
    });

    test('a conversion the current schema refuses', () async {
      final dir = copyFixture('v7_master_full');
      rewrite(dir, (m) => m['countInBars'] = 3);
      await expectRefused(dir, isA<SessionUnconvertible>());
    });

    test('a converted tempo the current schema refuses', () async {
      final dir = copyFixture('v7_master_full');
      rewrite(dir, (m) => m['tempoBpm'] = 400);
      await expectRefused(dir, isA<SessionUnconvertible>());
    });

    test('recorded at another sample rate', () async {
      await expectRefused(
        copyFixture('v7_master_full'),
        isA<SessionSampleRateMismatch>(),
        engine: FakeSessionEngine(sampleRate: 44100),
      );
    });
  });

  group('the original survives saving the converted session', () {
    /// An engine holding different audio under the same layer names.
    FakeSessionEngine newTake() =>
        FakeSessionEngine()
          ..seedTrack(0, Float32List.fromList(List.filled(2400, -0.5)));

    Future<void> expectOriginalOpens(String backup, String fixture) async {
      final opened = await repo().open(backup);
      expect(opened.conversion, isNotNull);
      for (final name in snapshotOf('$_fixtures/$fixture').keys) {
        if (name == Session.manifestName || name == 'mixdown.wav') continue;
        expect(
          File('$backup/$name').readAsBytesSync(),
          File('$_fixtures/$fixture/$name').readAsBytesSync(),
          reason: name,
        );
      }
    }

    test('after the conversion was written back', () async {
      final dir = copyFixture('v7_master_full');
      final repository = repo();
      await repository.commitConversion(
        dir,
        (await repository.open(dir)).conversion!,
      );

      await SessionRepository(
        guards: GuardRegistry(),
        engine: newTake(),
        syncDirectory: (_) {},
      ).save(dir, settings: const SessionSettings());

      expect(File('$dir/session.v7.json').existsSync(), isFalse);
      await expectOriginalOpens('$dir/session.v7', 'v7_master_full');
      expect(manifestOf(dir)['version'], Session.formatVersion);
      // A second save keeps the backup folder as it is.
      await SessionRepository(
        guards: GuardRegistry(),
        engine: newTake(),
        syncDirectory: (_) {},
      ).save(dir, settings: const SessionSettings());
      await expectOriginalOpens('$dir/session.v7', 'v7_master_full');
    });

    test('when the write-back never happened', () async {
      final dir = copyFixture('v7_master_full');

      await SessionRepository(
        guards: GuardRegistry(),
        engine: newTake(),
        syncDirectory: (_) {},
      ).save(dir, settings: const SessionSettings());

      await expectOriginalOpens('$dir/session.v7', 'v7_master_full');
      expect(manifestOf(dir)['version'], Session.formatVersion);
    });

    test('for a schema-1 bundle, whose stems are not layer files', () async {
      final dir = copyFixture('v1_loopy_8547affe7');

      await SessionRepository(
        guards: GuardRegistry(),
        engine: newTake(),
        syncDirectory: (_) {},
      ).save(dir, settings: const SessionSettings());

      await expectOriginalOpens('$dir/session.v1', 'v1_loopy_8547affe7');
      expect(File('$dir/track1.wav').existsSync(), isFalse);
    });

    group('when the save is cut off after its swap', () {
      late String root;
      late String bundle;

      setUp(() async {
        root = '${tempDir.path}/root';
        Directory(root).createSync();
        bundle = '$root/s-old';
        Directory(copyFixture('v7_master_full')).renameSync(bundle);
        final repository = repo();
        await repository.commitConversion(
          bundle,
          (await repository.open(bundle)).conversion!,
        );
      });

      SessionRepository catalog() => SessionRepository(
        guards: GuardRegistry(),
        engine: FakeSessionEngine(),
        sessionsRoot: () async => root,
        syncDirectory: (_) {},
      );

      test('the next catalog read finishes keeping the original', () async {
        // The state a power cut between the swap and the move leaves: the
        // new save in place and the previous bundle still beside it.
        Directory(bundle).renameSync('$bundle.old');
        await SessionRepository(
          guards: GuardRegistry(),
          engine: newTake(),
          syncDirectory: (_) {},
        ).save(bundle, settings: const SessionSettings());

        await catalog().listSessions();

        expect(Directory('$bundle.old').existsSync(), isFalse);
        await expectOriginalOpens('$bundle/session.v7', 'v7_master_full');
      });

      test('a move cut off part-way resumes into the same folder', () async {
        var cut = true;
        SessionRepository.debugOnKeepOriginal = (_) {
          if (cut) {
            cut = false;
            throw const FileSystemException('power cut');
          }
        };
        addTearDown(() => SessionRepository.debugOnKeepOriginal = null);

        await SessionRepository(
          guards: GuardRegistry(),
          engine: newTake(),
          syncDirectory: (_) {},
        ).save(bundle, settings: const SessionSettings());
        expect(Directory('$bundle.old/session.v7').existsSync(), isTrue);

        await catalog().listSessions();

        expect(Directory('$bundle.old').existsSync(), isFalse);
        expect(Directory('$bundle/session.v7.2').existsSync(), isFalse);
        await expectOriginalOpens('$bundle/session.v7', 'v7_master_full');
      });
    });

    test('a failed save leaves the original bundle as it was', () async {
      final dir = copyFixture('v7_master_full');
      final before = snapshotOf(dir);
      SessionRepository.debugOnSaveWrite = (path) {
        if (path.endsWith(Session.manifestName)) {
          throw const FileSystemException('disk full');
        }
      };
      addTearDown(() => SessionRepository.debugOnSaveWrite = null);

      await expectLater(
        SessionRepository(
          guards: GuardRegistry(),
          engine: newTake(),
          syncDirectory: (_) {},
        ).save(dir, settings: const SessionSettings()),
        throwsA(isA<FileSystemException>()),
      );

      expect(snapshotOf(dir), before);
    });
  });

  group('commitConversion order', () {
    test(
      'a backup that cannot be kept leaves the manifest unchanged',
      () async {
        final dir = copyFixture('v7_master_full');
        final repository = repo();
        final conversion = (await repository.open(dir)).conversion!;
        // A directory where the backup goes makes keeping it fail.
        Directory('$dir/session.v7.json').createSync();
        final before = File('$dir/${Session.manifestName}').readAsBytesSync();

        await expectLater(
          repository.commitConversion(dir, conversion),
          throwsA(isA<FileSystemException>()),
        );

        expect(File('$dir/${Session.manifestName}').readAsBytesSync(), before);
      },
    );

    test('a failed rename removes its temporary manifest', () async {
      final dir = copyFixture('v7_master_full');
      final repository = repo();
      final conversion = (await repository.open(dir)).conversion!;
      final before = File('$dir/${Session.manifestName}').readAsBytesSync();
      SessionRepository.debugOnReplaceManifest = (_) =>
          throw const FileSystemException('rename refused');
      addTearDown(() => SessionRepository.debugOnReplaceManifest = null);

      await expectLater(
        repository.commitConversion(dir, conversion),
        throwsA(isA<FileSystemException>()),
      );

      expect(File('$dir/${Session.manifestName}.tmp').existsSync(), isFalse);
      expect(File('$dir/${Session.manifestName}').readAsBytesSync(), before);
    });

    test('reports nothing written when the manifest changed', () async {
      final dir = copyFixture('v7_master_full');
      final repository = repo();
      final conversion = (await repository.open(dir)).conversion!;
      File('$dir/${Session.manifestName}').writeAsStringSync('{}');

      expect(await repository.commitConversion(dir, conversion), isFalse);
    });

    test(
      'the manifest is replaced by a rename, not rewritten in place',
      () async {
        final dir = copyFixture('v7_master_full');
        final repository = repo();
        final conversion = (await repository.open(dir)).conversion!;
        // A read-only manifest cannot be rewritten, only replaced.
        await Process.run('chmod', ['444', '$dir/${Session.manifestName}']);

        await repository.commitConversion(dir, conversion);

        expect(manifestOf(dir)['version'], Session.formatVersion);
        expect(File('$dir/${Session.manifestName}.tmp').existsSync(), isFalse);
      },
    );
  });

  test('a converted bundle with a broken layer stack reports it', () async {
    final dir = copyFixture('v7_master_full');
    final manifest = manifestOf(dir);
    final lane = (_first(manifest['tracks'])['lanes'] as List).first as Map;
    (lane['layers'] as List).removeLast();
    File('$dir/${Session.manifestName}')
        .writeAsStringSync(jsonEncode(manifest));

    await expectLater(repo().open(dir), throwsA(isA<SessionCorruptLayers>()));
  });

  group('a schema older than 7 written by its own commit', () {
    test('1: the saved transport settings, and each stem as lane 0', () async {
      final (:bundle, :conversion) = await repo().open(
        copyFixture('v1_loopy_8547affe7'),
        liveSettings: () => _live,
      );
      final session = bundle.session;
      expect(conversion!.fromVersion, 1);
      expect(session.tempoBpm, 96);
      expect(session.tempoSource, TempoSource.manual);
      expect((session.tsNum, session.tsDen), (4, 4));
      expect(session.syncTempo, isTrue);
      expect(session.recordTiming, RecordTiming.quarter);
      expect(session.quantizeDiv, GridDivision.quarter);
      expect(session.clickMode, ClickMode.playRec);
      expect(session.countInBars, 1);
      expect(session.laneChains, isEmpty);
      expect(session.monitors, isEmpty);
      final lane = session.tracks[1].lanes.single;
      expect(lane.layers.single.file, 'track1.wav');
      expect((lane.volume, lane.muted, lane.outputMask), (0.5, true, 0x3));
      expect(lane.inputChannel, -1);
      expect(
        (await stemsOf(bundle.laneStems))[(1, 0)]!.single,
        hasLength(4800),
      );
    });

    for (final (name, version) in const [
      ('v2_loopy_93f2f0cb5', 2),
      ('v3_loopy_319a7dc9d', 3),
    ]) {
      test('$version: a tempo derived from the loop', () async {
        final (:bundle, :conversion) = await repo().open(
          copyFixture(name),
          liveSettings: () => _live,
        );
        final session = bundle.session;
        expect(conversion!.fromVersion, version);
        // 2400 frames at 48 kHz is shorter than one 4/4 bar at 300 bpm, so
        // the engine's rule takes one bar at 300.
        expect(session.tempoBpm, 300);
        expect(session.tempoSource, TempoSource.derived);
        expect(session.loopBars, 1);
        expect(
          conversion.changes,
          contains(SessionConversionChange.tempoFromLoop),
        );
        // Bare-array chains of these schemas are kept as written.
        expect(session.laneChains.single.encoded, startsWith('['));
        expect(session.monitors.single.mode, 'on');
        expect(session.monitors.single.volume, 1);
        expect(session.trackChains, isEmpty);
        expect(session.allTracksChain, '');
        expect(session.syncTempo, _live.syncTempo);
      });
    }

    test('a loop of whole bars derives the tempo nearest 120', () {
      final manifest = manifestOf(copyFixture('v3_loopy_319a7dc9d'))
        ..['baseLengthFrames'] = 96000;
      final session = decodeSessionManifest(jsonEncode(manifest)).session;
      // 2 s at 48 kHz: one 4/4 bar is 120 bpm.
      expect((session.tempoBpm, session.loopBars), (120, 1));
    });

    for (final (name, version) in const [
      ('v4_loopy_fb8d7cc2b', 4),
      ('v5_loopy_b52c3d276', 5),
      ('v6_loopy_4dc33ac10', 6),
    ]) {
      test('$version: its saved grid, Once tracks and chains', () async {
        final dir = copyFixture(name);
        final original = manifestOf(dir);
        final (:bundle, :conversion) = await repo().open(dir);
        final session = bundle.session;
        expect(conversion!.fromVersion, version);
        expect(session.tempoBpm, 110);
        expect(session.tempoSource, TempoSource.manual);
        expect(session.tsNum, 3);
        expect(session.looperMode, LooperMode.sync);
        expect(session.trackOneShotOverrides, {1: true});
        expect(session.tracks[0].lanes.single.undoCount, 1);
        expect(
          session.allTracksChain,
          version >= 5 ? original['masterChain'] : '',
        );
        expect(session.trackChains, hasLength(version >= 5 ? 1 : 0));
      });
    }
  });

  group('steps', () {
    Map<String, dynamic> v7() => manifestOf(copyFixture('v7_master_full'));

    Session convert(Map<String, dynamic> manifest) =>
        decodeSessionManifest(jsonEncode(manifest)).session;

    test('a master track length preset becomes the track setting', () {
      final manifest = v7();
      ((manifest['tracks'] as List)[1] as Map)['lengthPresetBars'] = 2;
      expect(convert(manifest).trackLengthPresetOverrides, {1: 2});
    });

    test('a per-track One Shot flag becomes the track setting', () {
      final manifest = v7()..['oneShotChannels'] = <int>[];
      expect(convert(manifest).trackOneShotOverrides, {2: true});
    });

    test('a monitor without a gate name follows its enabled flag', () {
      final manifest = v7();
      for (final (i, enabled) in [(0, false), (1, true)]) {
        ((manifest['monitors'] as List)[i] as Map)
          ..remove('mode')
          ..['enabled'] = enabled;
      }
      expect(convert(manifest).monitors.map((m) => m.mode), ['off', 'on']);
    });

    test("the slices' Once default becomes the session default", () {
      final manifest = manifestOf(copyFixture('v8_slices_be987759d'))
        ..['defaultOnce'] = true;
      expect(convert(manifest).defaultOneShot, isTrue);
    });

    test('a schema-9 Master insert becomes output bus 0', () {
      final manifest = manifestOf(copyFixture('v9_trunk_623a5a7ba'));
      final chain = _first(manifest['outputChains'])['encoded'];
      (manifest['outputChains'] as List).removeAt(0);
      manifest['masterChain'] = chain;
      expect(
        convert(manifest).outputChains.single,
        SessionOutputChain(bus: 0, encoded: chain as String),
      );
    });

    test('a Master insert beside an output bus 0 chain cannot convert', () {
      final manifest = manifestOf(copyFixture('v9_trunk_623a5a7ba'));
      _first(manifest['outputChains'])['bus'] = 0;
      manifest['masterChain'] = '{"entries":[]}';
      expect(() => convert(manifest), throwsA(isA<SessionUnconvertible>()));
    });

    test('the strict decoder still reads only the current schema', () {
      expect(
        () => Session.fromJson(v7()),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
    });
  });
}

Map<String, dynamic> _first(Object? list) =>
    (list! as List<dynamic>).first as Map<String, dynamic>;
