import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/session/session_mapping.dart';
import 'package:segno_engine/segno_engine.dart'
    show MockAudioEngine, PumpedNativeEngine;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';

/// Real bundles written by every schema's own save path (#1196), opened and
/// applied through the app's own mapping onto a real `LooperRepository`.
const _fixtures = 'packages/session_repository/test/fixtures/sessions';

void main() {
  late MockAudioEngine engine;
  late LooperRepository looper;
  late Directory tempDir;

  setUp(() {
    engine = MockAudioEngine();
    looper = LooperRepository(engine: engine)
      ..startEngine(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 2,
          outputChannels: 2,
        ),
      );
    tempDir = Directory.systemTemp.createTempSync('segno_conversion');
  });

  tearDown(() async {
    await looper.dispose();
    tempDir.deleteSync(recursive: true);
  });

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

  List<TrackEffectType?> typesOf(Iterable<TrackEffect> effects) => [
    for (final effect in effects)
      if (effect is BuiltInEffect) effect.type else null,
  ];

  test(
    'a schema-7 bundle from master maps with its chains and monitors',
    () async {
      final opened = await SessionRepository(
        guards: GuardRegistry(),
        engine: engine,
        syncDirectory: (_) {},
      ).open(copyFixture('v7_master_full'));
      final rig = rigFromBundle(opened.bundle);

      expect(
        MixSettingsSnapshot.fromRig(
          rig,
          consoleInputs: const InputSetup.empty(),
        ).isValid,
        isTrue,
      );
      expect(
        typesOf(decodeFxChain(opened.bundle.session.allTracksChain).entries),
        [TrackEffectType.filter],
      );
      expect(typesOf(rig.laneChains[(0, 0)]!.entries), [
        TrackEffectType.delay,
        TrackEffectType.reverb,
      ]);
      expect(rig.laneChains[(0, 1)]!.chainEnabled, isFalse);
      expect(typesOf(rig.trackChains[1]!.entries), [TrackEffectType.tremolo]);
      expect(rig.monitors.map((m) => m.mode), [
        MonitorMode.auto,
        MonitorMode.on,
      ]);
      expect(typesOf(rig.monitors.first.effects), [TrackEffectType.echo]);
    },
  );

  for (final name in const [
    'v1_loopy_8547affe7',
    'v2_loopy_93f2f0cb5',
    'v3_loopy_319a7dc9d',
    'v4_loopy_fb8d7cc2b',
    'v5_loopy_b52c3d276',
    'v6_loopy_4dc33ac10',
    'v7_master_empty',
    'v8_slices_be987759d',
    'v8_trunk_a0a54e57e',
    'v9_slices_95dcea0d8',
    'v9_trunk_623a5a7ba',
    'v10_trunk_a921bd9a9',
    'v11_trunk_5c163d11f',
    'v12_peel_097e1ef68',
    'v13_reverse_576826cfa',
    'v14_length_1168',
    'v15_length_backing',
    'v16_audio_tempo',
    'v17_anchor',
    'v18_recorded_input',
    'v19_heard',
    'v20_instruments',
    'v21_ableton',
    'v22_button_notes',
    'v23_console_pedals',
    'v24_track_names',
    'v25_monitor_through',
    'v26_speed_transpose',
    'v27_rhythm_tracks',
    'v28_fade_passes',
    'v29_rack_sound',
    'v30_rack_chains',
    'v31_loop_quantize',
    'v32_note_effects',
    'v33_layers',
    'v34_recorded_rates',
  ]) {
    test('$name maps to a valid rig', () async {
      final opened = await SessionRepository(
        guards: GuardRegistry(),
        engine: engine,
        syncDirectory: (_) {},
      ).open(copyFixture(name));
      final rig = rigFromBundle(opened.bundle);
      expect(
        MixSettingsSnapshot.fromRig(
          rig,
          consoleInputs: const InputSetup.empty(),
        ).isValid,
        isTrue,
      );
      expect(
        opened.conversion?.fromVersion,
        name.startsWith('v34') ? isNull : isNotNull,
      );
    });
  }

  group('on the native engine', () {
    late PumpedNativeEngine native;
    late LooperRepository nativeLooper;
    Timer? pumpDriver;

    setUp(() async {
      native = PumpedNativeEngine();
      nativeLooper = LooperRepository(engine: native)
        ..startEngine(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
            maxLoopFrames: 48000,
          ),
        );
      native.pump(frames: 0);
      expect(await nativeLooper.settleMixSettings(), EngineResult.ok);
      pumpDriver = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => native.pump(frames: 0),
      );
    });

    tearDown(() async {
      pumpDriver?.cancel();
      await nativeLooper.dispose();
    });

    test('a converted schema-7 bundle applies with its audio, history, '
        'chains and monitors', () async {
      final opened = await SessionRepository(
        guards: GuardRegistry(),
        engine: native,
        syncDirectory: (_) {},
      ).open(copyFixture('v7_master_full'));

      await nativeLooper.applySession(
        rigFromBundle(opened.bundle),
        clearPollInterval: const Duration(milliseconds: 1),
      );

      final tracks = native.snapshot().tracks;
      expect(tracks[0].undoDepth, 2);
      expect((tracks[2].undoDepth, tracks[2].redoDepth), (2, 1));
      expect(tracks[1].lengthFrames, 4800);
      expect(tracks.take(3).map((t) => t.fade.amount), [1, 1, 1]);
      expect(typesOf(nativeLooper.allTracksChainEnvelope().entries), [
        TrackEffectType.filter,
      ]);
      expect(typesOf(nativeLooper.laneEffects(0, 0)), [
        TrackEffectType.delay,
        TrackEffectType.reverb,
      ]);
      expect(nativeLooper.monitorMode(0), MonitorMode.auto);
    });

    test('a schema-19 bundle applies with its heard images (#1713)', () async {
      // The fixture's count-in with Sound start, its 4-bar length preset and
      // its retime are settings this one-second engine refuses at restore,
      // which is not what this test is about: the rig recalls unretimed.
      final dir = copyFixture('v19_heard');
      final manifest = File('$dir/${Session.manifestName}');
      manifest.writeAsStringSync(
        jsonEncode({
          ...jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>,
          'autoRecord': false,
          'defaultLengthPresetBars': 0,
          'trackLengthPresetOverrides': <String, dynamic>{},
          'recordedTempoBpm': 0,
          'recordedLengthFrames': 0,
        }),
      );
      final opened = await SessionRepository(
        guards: GuardRegistry(),
        engine: native,
        syncDirectory: (_) {},
      ).open(dir);

      await nativeLooper.applySession(
        rigFromBundle(opened.bundle),
        clearPollInterval: const Duration(milliseconds: 1),
      );

      // Track 0's undo images are ordinals 0 and 1, its live image 2.
      final heard = (await stemsOf(opened.bundle.heardStems))[(0, 0)]!;
      expect(native.snapshot().tracks[0].lanes[0].heard, isTrue);
      expect(native.exportLayerHeard(0, 0, 0), heard[0]);
      expect(native.exportLayerHeard(0, 0, 1), isEmpty);
      expect(native.exportLayerHeard(0, 0, 2), heard[2]);
      expect(native.exportTrackLaneHeard(0, 0), heard[2]);
      // A take restored without one plays clean through its chain.
      expect(native.snapshot().tracks[1].lanes[0].heard, isFalse);
    });

    // v1 and v2 predate the stored looper mode, so they open in Multi with a
    // 2x track. Multi holds one loop length (SEG-200) and the engine refuses
    // them at commit; there is no migration.
    for (final name in const ['v1_loopy_8547affe7', 'v2_loopy_93f2f0cb5']) {
      test('$name is refused: Multi holds one loop length', () async {
        final opened = await SessionRepository(
          guards: GuardRegistry(),
          engine: native,
          syncDirectory: (_) {},
        ).open(copyFixture(name));

        await expectLater(
          nativeLooper.applySession(
            rigFromBundle(opened.bundle),
            clearPollInterval: const Duration(milliseconds: 1),
          ),
          throwsA(
            isA<LooperModeMismatch>().having(
              (e) => e.result,
              'result',
              'modeMismatch',
            ),
          ),
        );
      });
    }

    for (final (name, lengths) in const [
      ('v4_loopy_fb8d7cc2b', [2400, 4800]),
    ]) {
      test('$name applies with its tracks', () async {
        final opened = await SessionRepository(
          guards: GuardRegistry(),
          engine: native,
          syncDirectory: (_) {},
        ).open(copyFixture(name));

        await nativeLooper.applySession(
          rigFromBundle(opened.bundle),
          clearPollInterval: const Duration(milliseconds: 1),
        );

        final snapshot = native.snapshot();
        expect(
          snapshot.tracks.take(lengths.length).map((t) => t.lengthFrames),
          lengths,
        );
        expect(snapshot.tempoBpm, opened.bundle.session.tempoBpm);
      });
    }
  });
}
