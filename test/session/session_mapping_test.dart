import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart'
    show
        AbletonChain,
        AbletonEffect,
        AbletonReturn,
        AbletonSound,
        ChainPad,
        ChainRange,
        ChainRests,
        ComputerKeys,
        Instrument,
        InstrumentsWorkingCopy,
        KeyMapping,
        MidiNoteInput,
        NoteRemap,
        PatchSound,
        RemapTrigger,
        SampleZone,
        Tombstone;
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/session/new_loop_template.dart';
import 'package:segno/session/session_mapping.dart';
// The chains a performance arm records cross the boundary as ENGINE models
// (the manifest embeds them as canonical JSON), so the assertions on them name
// the engine types under an `le` prefix — everything else here is domain.
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, LaneSnapshot, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_audio_engine.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

void main() {
  test(
    'pair image and untouched fader survive a file save and recall',
    () async {
      final empty = EngineSnapshot(
        isRunning: true,
        devicePresent: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        inputChannels: 2,
        outputChannels: 2,
        tracks: List.generate(8, (_) => const TrackSnapshot.empty()),
      );
      final engine = FakeAudioEngine()..nextSnapshot = empty;
      final ticker = StreamController<void>.broadcast();
      final looper = LooperRepository(engine: engine, ticker: ticker.stream)
        ..startEngine(const EngineConfig(sampleRate: 48000));
      final directory = Directory.systemTemp.createTempSync(
        'session_pair_image',
      );
      addTearDown(ticker.close);
      addTearDown(looper.dispose);
      addTearDown(() => directory.deleteSync(recursive: true));

      expect(looper.setInputPair(input: 0, paired: true), EngineResult.ok);
      expect(looper.setPairBalance(input: 0, balance: 2 / 3), EngineResult.ok);
      expect(looper.record(), EngineResult.ok);
      expect(engine.laneVol[(0, 0)], closeTo(0.5, 1e-6));

      final pcm = Float32List.fromList([0.4, 0.4, 0.4, 0.4]);
      engine.laneExports[(0, 0)] = pcm;
      engine.nextSnapshot = EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        inputChannels: 2,
        outputChannels: 2,
        masterLengthFrames: 4,
        tracks: [
          const TrackSnapshot(
            state: le.TrackState.playing,
            volume: 0.5,
            muted: false,
            lengthFrames: 4,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            lanes: [
              LaneSnapshot(
                inputChannel: 0,
                outputMask: 3,
                volume: 0.5,
                muted: false,
                lengthFrames: 4,
                rms: 0,
                peak: 0,
                pan: -1,
              ),
            ],
          ),
          for (var channel = 1; channel < 8; channel++)
            const TrackSnapshot.empty(),
        ],
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      final live = looper.state.tracks.first.lanes.single;
      expect(live.volume, 1);
      expect(live.balance, closeTo(0.5, 1e-6));
      final files = SessionRepository(
        guards: GuardRegistry(),
        engine: engine,
        syncDirectory: (_) {},
      );
      await files.save(
        directory.path,
        chains: chainsFromLooper(
          looper,
          projection: FxChainPersistence(looper: looper),
        ),
        settings: settingsFromLooper(
          looper,
          fade: FadeDurations.defaults,
          recordStart: RecordStartSettings(countInBars: 0, soundStart: false),
          clickMode: looper.sessionTransport.clickMode,
          recordTiming: RecordTimingSnapshot(
            defaultTiming: looper.defaultRecordTiming,
            rememberedDivision: looper.sessionTransport.quantizeDiv,
            trackOverrides: looper.trackRecordTimingOverrides,
            captureLocked: false,
          ),
          recordLength: RecordLengthSnapshot(
            defaultBars: looper.sessionTransport.defaultLengthPresetBars,
            trackOverrides: looper.trackLengthPresetOverrides,
            mode: looper.sessionTransport.looperMode,
            captureLocked: false,
          ),
          clickVolume: 1,
          decay: DecaySnapshot(
            defaultPercent: looper.defaultOverdubDecay,
            trackOverrides: looper.trackOverdubDecayOverrides,
          ),
          oneShot: OneShotSnapshot(
            defaultOneShot: looper.defaultOneShot,
            trackOverrides: looper.trackOneShotOverrides,
          ),
          followTempo: InheritSnapshot(
            defaultValue: looper.defaultFollowTempo,
            trackOverrides: looper.trackFollowTempoOverrides,
          ),
          pitchMode: InheritSnapshot(
            defaultValue: looper.defaultPitchMode,
            trackOverrides: looper.trackPitchModeOverrides,
          ),
          loopQuantize: InheritSnapshot(
            defaultValue: looper.defaultLoopQuantize,
            trackOverrides: looper.trackLoopQuantizeOverrides,
          ),
        ),
      );
      final manifest = jsonDecode(
        await File('${directory.path}/${Session.manifestName}').readAsString(),
      ) as Map<String, dynamic>;
      final track =
          (manifest['tracks'] as List<dynamic>).single as Map<String, dynamic>;
      final savedLane =
          (track['lanes'] as List<dynamic>).single as Map<String, dynamic>;
      expect(savedLane['volume'], 1);
      expect(savedLane['balance'], closeTo(0.5, 1e-6));

      final bundle = await files.read(directory.path);
      expect(
        (await samplesOf(bundle.laneStems[(0, 0)]!.single)).first,
        closeTo(0.4, 1e-6),
      );
      final rig = rigFromBundle(bundle);
      final recalledEngine = FakeAudioEngine()..nextSnapshot = empty;
      final recalled = LooperRepository(engine: recalledEngine)
        ..startEngine(const EngineConfig(sampleRate: 48000));
      addTearDown(recalled.dispose);
      await recalled.applySession(rig, clearPollInterval: Duration.zero);
      expect(recalledEngine.laneVol[(0, 0)], closeTo(0.5, 1e-6));
      expect(
        recalledEngine.laneVol[(0, 0)]! *
            recalledEngine.exportLayer(0, 0, 0).first,
        closeTo(0.2, 1e-6),
      );
      // Reopening must clear the previous import before publishing this one.
      await recalled.applySession(rig, clearPollInterval: Duration.zero);
      expect(recalled.state.tracks.first.lengthFrames, 4);
      expect(recalledEngine.exportLayer(0, 0, 0), pcm);
      expect(recalledEngine.laneVol[(0, 0)], closeTo(0.5, 1e-6));
    },
  );

  group('settingsFromLooper', () {
    test('captures the exact published grid relationship', () {
      final looper = _MockLooperRepository();
      when(() => looper.sessionTransport).thenReturn(
        const TransportState(
          tempoBpm: 30,
          tempoSource: TempoSource.derived,
          loopBars: 7,
        ),
      );
      when(() => looper.defaultRecordTiming)
          .thenReturn(RecordTiming.immediately);
      when(() => looper.defaultOverdubDecay).thenReturn(0);
      when(() => looper.defaultOneShot).thenReturn(false);
      when(() => looper.trackRecordTimingOverrides).thenReturn(const {});
      when(() => looper.trackOverdubDecayOverrides).thenReturn(const {});
      when(() => looper.trackOneShotOverrides).thenReturn(const {});
      when(() => looper.trackLengthPresetOverrides).thenReturn(const {});
      when(looper.allMonitorThrough).thenReturn(const {});
      when(() => looper.state).thenReturn(const LooperState());
      when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
      expect(
        settingsFromLooper(
          looper,
          fade: FadeDurations.defaults,
          recordStart: RecordStartSettings(countInBars: 0, soundStart: false),
          clickMode: looper.sessionTransport.clickMode,
          recordTiming: RecordTimingSnapshot(
            defaultTiming: looper.defaultRecordTiming,
            rememberedDivision: looper.sessionTransport.quantizeDiv,
            trackOverrides: looper.trackRecordTimingOverrides,
            captureLocked: false,
          ),
          recordLength: RecordLengthSnapshot(
            defaultBars: looper.sessionTransport.defaultLengthPresetBars,
            trackOverrides: looper.trackLengthPresetOverrides,
            mode: looper.sessionTransport.looperMode,
            captureLocked: false,
          ),
          clickVolume: 1,
          decay: DecaySnapshot(
            defaultPercent: looper.defaultOverdubDecay,
            trackOverrides: looper.trackOverdubDecayOverrides,
          ),
          oneShot: OneShotSnapshot(
            defaultOneShot: looper.defaultOneShot,
            trackOverrides: looper.trackOneShotOverrides,
          ),
          followTempo: InheritSnapshot(
            defaultValue: true,
            trackOverrides: const {},
          ),
          pitchMode: InheritSnapshot(
            defaultValue: PitchMode.unchanged,
            trackOverrides: const {},
          ),
          loopQuantize: InheritSnapshot(
            defaultValue: LoopQuantize.off,
            trackOverrides: const {},
          ),
        ),
        isA<SessionSettings>()
            .having((s) => s.loopBars, 'loopBars', 7)
            // Bars only, as an engine before #1168 published: their beats.
            .having((s) => s.loopBeats, 'loopBeats', 28),
      );
    });

    test(
      'stopped desired settings survive save, read, and rig mapping',
      () async {
        final engine = FakeAudioEngine();
        final looper = LooperRepository(engine: engine);
        final directory = Directory.systemTemp.createTempSync(
          'session_settings',
        );
        addTearDown(looper.dispose);
        addTearDown(() => directory.deleteSync(recursive: true));
        looper
          ..setTempo(117)
          ..setTimeSignature(7, 8)
          ..setSyncTempo(on: false)
          ..setRecordTiming(RecordTiming.eighth)
          ..setOverdubDecay(30)
          ..setOneShotSnapshot(
            defaultOneShot: true,
            trackOverrides: {0: false, 1: true},
          )
          ..setDefaultLengthPreset(8)
          ..setRecDub(enabled: true)
          ..setClickMode(ClickMode.rec)
          ..setClickOutput(0x2)
          ..setClickVolume(0.6)
          ..setRecordStartSettings(
            countInBars: 2,
            soundStart: false,
            editKind: RecordStartEditKind.restore,
          )
          ..setLooperMode(LooperMode.free)
          ..setTrackRecordTiming(channel: 0, timing: RecordTiming.eighth)
          ..setTrackOverdubDecay(channel: 0, percent: 30)
          ..setTrackOverdubDecay(channel: 1, percent: 0)
          ..setTrackLengthPreset(channel: 0, bars: 4)
          ..setFollowTempoSettings(
            defaultFollow: false,
            trackOverrides: {1: true},
          )
          ..setPitchModeSettings(
            defaultMode: PitchMode.followsSpeed,
            trackOverrides: {2: PitchMode.unchanged},
          );
        expect(engine.snapshot().isRunning, isFalse);
        expect(engine.snapshot().tempoBpm, 0);
        final settings = settingsFromLooper(
          looper,
          fade: FadeDurations.defaults,
          recordStart: RecordStartSettings(countInBars: 2, soundStart: false),
          clickMode: looper.sessionTransport.clickMode,
          recordTiming: RecordTimingSnapshot(
            defaultTiming: looper.defaultRecordTiming,
            rememberedDivision: looper.sessionTransport.quantizeDiv,
            trackOverrides: looper.trackRecordTimingOverrides,
            captureLocked: false,
          ),
          recordLength: RecordLengthSnapshot(
            defaultBars: looper.sessionTransport.defaultLengthPresetBars,
            trackOverrides: looper.trackLengthPresetOverrides,
            mode: looper.sessionTransport.looperMode,
            captureLocked: false,
          ),
          clickVolume: .6,
          decay: DecaySnapshot(
            defaultPercent: looper.defaultOverdubDecay,
            trackOverrides: looper.trackOverdubDecayOverrides,
          ),
          oneShot: OneShotSnapshot(
            defaultOneShot: looper.defaultOneShot,
            trackOverrides: looper.trackOneShotOverrides,
          ),
          followTempo: InheritSnapshot(
            defaultValue: looper.defaultFollowTempo,
            trackOverrides: looper.trackFollowTempoOverrides,
          ),
          pitchMode: InheritSnapshot(
            defaultValue: looper.defaultPitchMode,
            trackOverrides: looper.trackPitchModeOverrides,
          ),
          loopQuantize: InheritSnapshot(
            defaultValue: looper.defaultLoopQuantize,
            trackOverrides: looper.trackLoopQuantizeOverrides,
          ),
        );
        final repository = SessionRepository(
          guards: GuardRegistry(),
          engine: engine,
          syncDirectory: (_) {},
        );
        await repository.save(directory.path, settings: settings);
        final rig = rigFromBundle(await repository.read(directory.path));
        expect(rig.tracks, isEmpty);
        expect(rig.tempoBpm, 117);
        expect(rig.tempoSource, TempoSource.manual);
        expect(rig.tsNum, 7);
        expect(rig.tsDen, 8);
        expect(rig.syncTempo, isFalse);
        expect(rig.quantizeDiv, GridDivision.eighth);
        expect(rig.recordTiming, RecordTiming.eighth);
        expect(rig.overdubDecay, 30);
        expect(rig.defaultOneShot, isTrue);
        expect(rig.defaultLengthPresetBars, 8);
        expect(rig.recDub, isTrue);
        expect(rig.autoRecord, isFalse);
        expect(rig.clickMode, ClickMode.rec);
        expect(rig.clickMask, 0x2);
        expect(rig.clickVolume, 0.6);
        expect(rig.countInBars, 2);
        expect(rig.looperMode, LooperMode.free);
        expect(rig.primaryTrack, -1);
        expect(rig.trackRecordTimingOverrides, {0: RecordTiming.eighth});
        expect(rig.trackOverdubDecayOverrides, {0: 30, 1: 0});
        expect(rig.trackOneShotOverrides, {0: false, 1: true});
        expect(rig.trackLengthPresetOverrides, {0: 4});
        expect(rig.trackPans, isEmpty);
        expect(rig.defaultFollowTempo, isFalse);
        expect(rig.trackFollowTempoOverrides, {1: true});
        expect(rig.defaultPitchMode, PitchMode.followsSpeed);
        expect(rig.trackPitchModeOverrides, {2: PitchMode.unchanged});
        // A save with no takes carries no recorded pair.
        expect(rig.recordedTempoBpm, 0);
        expect(rig.retimed, isFalse);

        looper
          ..setTrackRecordTiming(channel: 0, timing: null)
          ..setTrackOverdubDecay(channel: 0, percent: null)
          ..setOneShotSnapshot(defaultOneShot: true, trackOverrides: {1: true})
          ..setTrackLengthPreset(channel: 0, bars: null)
          ..setRecordStartSettings(
            countInBars: 0,
            soundStart: true,
            editKind: RecordStartEditKind.restore,
          );
        final inherited = settingsFromLooper(
          looper,
          fade: FadeDurations.defaults,
          recordStart: RecordStartSettings(countInBars: 0, soundStart: true),
          clickMode: looper.sessionTransport.clickMode,
          recordTiming: RecordTimingSnapshot(
            defaultTiming: looper.defaultRecordTiming,
            rememberedDivision: looper.sessionTransport.quantizeDiv,
            trackOverrides: looper.trackRecordTimingOverrides,
            captureLocked: false,
          ),
          recordLength: RecordLengthSnapshot(
            defaultBars: looper.sessionTransport.defaultLengthPresetBars,
            trackOverrides: looper.trackLengthPresetOverrides,
            mode: looper.sessionTransport.looperMode,
            captureLocked: false,
          ),
          clickVolume: 1,
          decay: DecaySnapshot(
            defaultPercent: looper.defaultOverdubDecay,
            trackOverrides: looper.trackOverdubDecayOverrides,
          ),
          oneShot: OneShotSnapshot(
            defaultOneShot: looper.defaultOneShot,
            trackOverrides: looper.trackOneShotOverrides,
          ),
          followTempo: InheritSnapshot(
            defaultValue: looper.defaultFollowTempo,
            trackOverrides: looper.trackFollowTempoOverrides,
          ),
          pitchMode: InheritSnapshot(
            defaultValue: looper.defaultPitchMode,
            trackOverrides: looper.trackPitchModeOverrides,
          ),
          loopQuantize: InheritSnapshot(
            defaultValue: looper.defaultLoopQuantize,
            trackOverrides: looper.trackLoopQuantizeOverrides,
          ),
        );
        expect(inherited.trackRecordTimingOverrides, isEmpty);
        expect(inherited.trackOverdubDecayOverrides, {1: 0});
        expect(inherited.trackOneShotOverrides, {1: true});
        expect(inherited.trackLengthPresetOverrides, isEmpty);
        expect(inherited.autoRecord, isTrue);
        expect(inherited.countInBars, 0);
        // A previously captured payload does not change as the rig is edited.
        expect(settings.trackRecordTimingOverrides, {0: RecordTiming.eighth});
        expect(settings.trackOverdubDecayOverrides, {0: 30, 1: 0});
        expect(settings.trackOneShotOverrides, {0: false, 1: true});
        expect(settings.trackLengthPresetOverrides, {0: 4});
      },
    );
  });

  group('chainsFromLooper', () {
    late LooperRepository looper;

    setUp(() {
      looper = _MockLooperRepository();
      when(() => looper.sessionRevision).thenReturn(0);
      when(looper.allLaneChains).thenReturn(const {});
      when(looper.allTrackChains).thenReturn(const {});
      when(looper.allOutputChains).thenReturn(const {});
      when(looper.allTracksChainEnvelope).thenReturn(const FxChainEnvelope());
      when(looper.allMonitors).thenReturn(const {});
    });

    test('captures an enabled DRY monitor (no FX) as a SessionMonitor', () {
      // The regression: a monitor with no FX chain was dropped on save. It must
      // still be persisted so it round-trips instead of being disabled on load.
      when(looper.allMonitors).thenReturn(const {
        1: InputMonitor(input: 1, mode: MonitorMode.on, outputMask: 0x2),
      });

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );

      expect(chains.monitors, hasLength(1));
      final monitor = chains.monitors.single;
      expect(monitor.input, 1);
      expect(monitor.mode, 'on');
      expect(monitor.outputMask, 0x2);
      expect(monitor.volume, 1.0);
      expect(monitor.muted, isFalse);
      // A dry monitor encodes to the empty (enabled) envelope.
      expect(decodeFxChain(monitor.encoded), const FxChainEnvelope());
    });

    test('saves the monitor gate by its canonical mode', () {
      when(looper.allMonitors).thenReturn(const {
        0: InputMonitor(input: 0, mode: MonitorMode.auto),
        1: InputMonitor(input: 1, mode: MonitorMode.on),
        2: InputMonitor(input: 2),
      });

      final saved = {
        for (final m in chainsFromLooper(
          looper,
          projection: FxChainPersistence(looper: looper),
        ).monitors)
          m.input: m,
      };

      expect(saved[0]!.mode, 'auto');
      expect(saved[1]!.mode, 'on');
      expect(saved[2]!.mode, 'off');
    });

    test('carries a monitor FX chain through the encoding', () {
      when(looper.allMonitors).thenReturn({
        0: InputMonitor(
          input: 0,
          mode: MonitorMode.on,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
      });

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );

      final decoded = decodeFxChain(chains.monitors.single.encoded).entries;
      expect((decoded.single as BuiltInEffect).type, TrackEffectType.reverb);
    });

    test('writes no monitor pan (slice 3): the load rebuilds it from the '
        'input setup', () {
      when(looper.allMonitors).thenReturn(const {
        0: InputMonitor(input: 0, mode: MonitorMode.on, pan: -1),
      });

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );

      expect(chains.monitors.single.toJson().containsKey('pan'), isFalse);
    });

    test('emits no monitors when none are configured', () {
      expect(
        chainsFromLooper(
          looper,
          projection: FxChainPersistence(looper: looper),
        ).monitors,
        isEmpty,
      );
    });

    test('encodes every stage as the chain ENVELOPE — chain flag, per-slot '
        'enabled bits and inheritance meta all inside the string (R15)', () {
      when(looper.allLaneChains).thenReturn({
        (0, 0): FxChainEnvelope(
          chainEnabled: false,
          meta: const FxChainMeta(inheritedFrom: [1, 2]),
          entries: [
            BuiltInEffect(
              type: TrackEffectType.drive,
              enabled: false,
              slotId: 'aa-1',
            ),
          ],
        ),
      });
      when(looper.allMonitors).thenReturn(const {
        0: InputMonitor(input: 0, mode: MonitorMode.on, chainEnabled: false),
      });

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );

      final lane = decodeFxChain(chains.laneChains.single.encoded);
      expect(lane.chainEnabled, isFalse);
      expect(lane.meta?.inheritedFrom, [1, 2]);
      final laneFx = lane.entries.single as BuiltInEffect;
      expect(laneFx.enabled, isFalse);
      expect(laneFx.slotId, 'aa-1');
      // A dry monitor whose chain flag is off still persists that flag — the
      // one place it can live is the envelope (no per-flag settings key).
      expect(decodeFxChain(chains.monitors.single.encoded).chainEnabled, false);
    });

    test("a rack entry's preset id and source values survive a save and a "
        'load', () {
      final entry = BuiltInEffect(
        type: TrackEffectType.none,
        enabled: false,
        slotId: 'tune-1',
        rack: const FxRack(id: 'rack-1', name: 'Midi Harm Mid'),
        module: 'Smart tune',
        presetId: 'midi-harm',
        source: const {
          'Smart Tune': 0,
          'Mode': 0,
          'Auto Source': 1,
          'Key': 0,
          'Scale Type': 1 / 13,
          'Speed': 0.4,
        },
      );
      when(looper.allLaneChains).thenReturn({
        (0, 0): FxChainEnvelope(entries: [entry]),
      });

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );
      final written = Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 4,
        tracks: const [
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 4,
            lanes: [
              SessionLane(
                lane: 0,
                volume: 1,
                muted: false,
                outputMask: 0x3,
                inputChannel: 0,
                layers: [SessionLayer(file: 'track0_lane0_L0.wav')],
                history: TrackHistory.none,
              ),
            ],
          ),
        ],
        laneChains: chains.laneChains,
      );
      final read = Session.fromJson(
        jsonDecode(jsonEncode(written.toJson())) as Map<String, dynamic>,
      );

      final rig = rigFromBundle((
        session: read,
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [
            RecordedSamples(Float32List.fromList([1, 1, 1, 1])),
          ],
        },
      ));

      final loaded = rig.laneChains[(0, 0)]!.entries.single as BuiltInEffect;
      expect(loaded, entry);
      expect(loaded.presetId, 'midi-harm');
      expect(loaded.source, entry.source);
    });

    test('the All tracks chain round-trips as an envelope, and a rig with '
        'none writes the empty-string spelling (slice 3e)', () {
      when(looper.allTracksChainEnvelope).thenReturn(
        FxChainEnvelope(entries: [BuiltInEffect(type: TrackEffectType.reverb)]),
      );

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );
      expect(chains.allTracksChain, isNotEmpty);
      expect(
        decodeFxChain(chains.allTracksChain).entries.single,
        BuiltInEffect(type: TrackEffectType.reverb),
      );

      // A rig with no All tracks state writes the manifest's one way to say
      // "empty", the Master rule exactly.
      when(looper.allTracksChainEnvelope).thenReturn(const FxChainEnvelope());
      expect(
        chainsFromLooper(
          looper,
          projection: FxChainPersistence(looper: looper),
        ).allTracksChain,
        '',
      );
    });

    test('captures Track and destination output chains as envelopes', () {
      when(looper.allTrackChains).thenReturn({
        1: FxChainEnvelope(
          chainEnabled: false,
          entries: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
      });
      when(looper.allOutputChains).thenReturn({
        0: FxChainEnvelope(
          entries: [BuiltInEffect(type: TrackEffectType.filter)],
        ),
      });

      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );

      expect(chains.trackChains.single.channel, 1);
      final track = decodeFxChain(chains.trackChains.single.encoded);
      expect(track.chainEnabled, isFalse);
      expect(
        (track.entries.single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
      final output = decodeFxChain(chains.outputChains.single.encoded);
      expect(chains.outputChains.single.bus, 0);
      expect(output.chainEnabled, isTrue);
      expect(
        (output.entries.single as BuiltInEffect).type,
        TrackEffectType.filter,
      );
    });

    test('omits unconfigured output chains from the manifest', () {
      final chains = chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      );

      expect(chains.trackChains, isEmpty);
      expect(chains.outputChains, isEmpty);
    });
  });

  group('performanceChainsFromLooper', () {
    late LooperRepository looper;

    setUp(() {
      looper = _MockLooperRepository();
      when(() => looper.lastState).thenReturn(const LooperState());
      when(looper.allLaneChains).thenReturn(const {});
      when(looper.allTrackChains).thenReturn(const {});
      when(looper.allOutputChains).thenReturn(const {});
      when(looper.allTracksChainEnvelope).thenReturn(const FxChainEnvelope());
      when(looper.monitorsAsHeard).thenReturn(const {});
      when(() => looper.limiterEnabled).thenReturn(true);
      when(() => looper.limiterCeiling).thenReturn(0.99);
    });

    test('maps every lane chain to its (channel, lane) address', () {
      when(looper.allLaneChains).thenReturn({
        (0, 1): FxChainEnvelope(
          entries: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
        (2, 0): FxChainEnvelope(
          entries: [BuiltInEffect(type: TrackEffectType.delay)],
        ),
      });

      final chains = performanceChainsFromLooper(looper);

      expect(
        chains.laneChains.map((c) => (c.channel, c.lane)),
        containsAll(<(int, int)>[(0, 1), (2, 0)]),
      );
    });

    test('says what each lane was recorded from, with pedals or without', () {
      when(looper.allLaneChains).thenReturn({
        (0, 1): FxChainEnvelope(
          entries: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
        (0, 2): FxChainEnvelope(
          entries: [BuiltInEffect(type: TrackEffectType.delay)],
        ),
      });
      when(() => looper.lastState).thenReturn(
        const LooperState(
          tracks: [
            Track(
              lanes: [
                // The first input is 0.
                Lane(recordedInput: 0, lengthFrames: 48),
                Lane(recordedInput: 5, lengthFrames: 48),
                Lane(recordedInput: 6),
              ],
            ),
          ],
        ),
      );

      final chains = performanceChainsFromLooper(looper).laneChains;

      expect(
        {for (final c in chains) (c.channel, c.lane): c.input},
        {(0, 0): 0, (0, 1): 5, (0, 2): null},
      );
    });

    test('carries built-in effect params across the engine boundary', () {
      // The manifest embeds the ENGINE models as canonical JSON, so the
      // per-effect params must survive the domain → engine conversion intact.
      when(looper.allLaneChains).thenReturn({
        (0, 0): FxChainEnvelope(
          entries: [
            BuiltInEffect(
              type: TrackEffectType.octaver,
              params: const [7, 0.5],
            ),
          ],
        ),
      });

      final effects = performanceChainsFromLooper(looper)
          .laneChains
          .single
          .effects;

      final effect =
          le.TrackEffect.fromJson(effects.single.toJson()) as le.BuiltInEffect;
      expect(effect.type, le.TrackEffectType.octaver);
      expect(effect.params.take(2), [7, 0.5]);
    });

    test('carries a plugin entry ref, state and name across the boundary', () {
      when(looper.allLaneChains).thenReturn({
        (1, 0): const FxChainEnvelope(
          entries: [
            PluginEffect(
              ref: PluginRef(
                format: PluginFormat.vst3,
                id: 'com.example.chorus',
                version: 0x00020100,
              ),
              paramValues: {3: 0.25},
              state: 'YmFzZTY0',
              name: 'Chorus',
            ),
          ],
        ),
      });

      final effects = performanceChainsFromLooper(looper)
          .laneChains
          .single
          .effects;

      final effect =
          le.TrackEffect.fromJson(effects.single.toJson()) as le.PluginEffect;
      expect(effect.ref.format, le.PluginFormat.vst3);
      expect(effect.ref.id, 'com.example.chorus');
      expect(effect.ref.version, 0x00020100);
      expect(effect.paramValues, {3: 0.25});
      expect(effect.state, 'YmFzZTY0');
      expect(effect.name, 'Chorus');
    });

    test('captures a monitor routing/mix and its chain', () {
      when(looper.monitorsAsHeard).thenReturn({
        1: InputMonitor(
          input: 1,
          mode: MonitorMode.on,
          outputMask: 0x2,
          volume: 0.75,
          muted: true,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
      });

      final monitor = performanceChainsFromLooper(looper).monitors.single;

      expect(monitor.input, 1);
      expect(monitor.enabled, isTrue);
      expect(monitor.outputMask, 0x2);
      expect(monitor.volume, 0.75);
      expect(monitor.muted, isTrue);
      expect(
        (le.TrackEffect.fromJson(
          monitor.effects.single.toJson(),
        ) as le.BuiltInEffect).type,
        le.TrackEffectType.reverb,
      );
    });

    test('captures an enabled DRY monitor (no FX)', () {
      // Same rule as the session save: the capture documents every configured
      // monitor, not just the ones carrying an FX chain.
      when(looper.monitorsAsHeard)
          .thenReturn(const {0: InputMonitor(input: 0, mode: MonitorMode.on)});

      final monitor = performanceChainsFromLooper(looper).monitors.single;

      expect(monitor.input, 0);
      expect(monitor.enabled, isTrue);
      expect(monitor.effects, isEmpty);
    });

    test('records the BUS stages and every chain-enabled flag (R20/R3)', () {
      when(looper.allLaneChains).thenReturn({
        (0, 0): FxChainEnvelope(
          chainEnabled: false,
          entries: [BuiltInEffect(type: TrackEffectType.drive)],
        ),
      });
      when(looper.allTrackChains).thenReturn({
        1: FxChainEnvelope(
          chainEnabled: false,
          entries: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
      });
      when(looper.allOutputChains).thenReturn({
        0: FxChainEnvelope(
          chainEnabled: false,
          entries: [
            BuiltInEffect(type: TrackEffectType.filter, enabled: false),
          ],
        ),
      });
      when(looper.monitorsAsHeard).thenReturn(const {
        0: InputMonitor(input: 0, mode: MonitorMode.on, chainEnabled: false),
      });

      final chains = performanceChainsFromLooper(looper);

      // A bypassed chain must replay bypassed, so every flag is recorded —
      // the manifest is the only place a replay can learn them from.
      expect(chains.laneChains.single.chainEnabled, isFalse);
      expect(chains.monitors.single.chainEnabled, isFalse);
      expect(chains.trackChains.single.channel, 1);
      expect(chains.trackChains.single.chainEnabled, isFalse);
      expect(
        (le.TrackEffect.fromJson(
          chains.trackChains.single.effects.single.toJson(),
        ) as le.BuiltInEffect).type,
        le.TrackEffectType.reverb,
      );
    });

    test('reads the real master-limiter state, even for an empty rig', () {
      final chains = performanceChainsFromLooper(looper);

      expect(chains.laneChains, isEmpty);
      expect(chains.monitors, isEmpty);
      // The bug this part fixes: an empty rig is fine, an empty LIMITER is
      // not — the engine cannot report it, so it comes from the repository.
      expect(chains.limiterEnabled, isTrue);
      expect(chains.limiterCeiling, 0.99);
    });
  });

  group('rigFromBundle', () {
    // Direct (always-on) coverage of `rigFromBundle`'s lane/track drop
    // branches — the env-var-gated round-trip test only covers the happy path.
    SessionLane lane(int index, String file) => SessionLane(
      lane: index,
      volume: 1,
      muted: false,
      outputMask: 0x3,
      inputChannel: index,
      layers: [SessionLayer(file: file)],
      history: TrackHistory.none,
    );

    Session sessionWith(List<SessionTrack> tracks) => Session(
      sampleRate: 48000,
      channels: 1,
      baseLengthFrames: 4,
      tracks: tracks,
    );

    test("carries each lane's recorded input to the rig (#1678)", () {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      final rig = rigFromBundle((
        session: sessionWith([
          const SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 4,
            lanes: [
              SessionLane(
                lane: 0,
                volume: 1,
                muted: false,
                outputMask: 0x3,
                inputChannel: 0,
                recordedInput: 2,
                layers: [SessionLayer(file: 'track0_lane0_L0.wav')],
                history: TrackHistory.none,
              ),
            ],
          ),
        ]),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
        },
      ));
      final lane = rig.tracks.single.lanes.single;
      expect(lane.inputChannel, 0);
      expect(lane.recordedInput, 2);
    });

    test('maps bare-array FX payloads and current chain envelopes', () {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      final bare = encodeTrackEffects([
        BuiltInEffect(type: TrackEffectType.drive),
      ]);
      final envelope = encodeFxChain(
        FxChainEnvelope(
          chainEnabled: false,
          entries: [BuiltInEffect(type: TrackEffectType.reverb)],
        ),
      );
      final bundle = (
        session: Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          tracks: [
            SessionTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              multiple: 1,
              lengthFrames: 4,
              lanes: [lane(0, 'track0_lane0_L0.wav')],
            ),
          ],
          laneChains: [SessionLaneChain(channel: 0, lane: 0, encoded: bare)],
          monitors: [
            SessionMonitor(
              input: 0,
              mode: 'on',
              outputMask: 0x3,
              volume: 1,
              muted: false,
              encoded: envelope,
            ),
          ],
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
        },
      );

      final rig = rigFromBundle(bundle);

      final laneChain = rig.laneChains[(0, 0)]!.entries;
      expect((laneChain.single as BuiltInEffect).type, TrackEffectType.drive);
      final monitorChain = rig.monitors.single.effects;
      expect(
        (monitorChain.single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
    });

    test("the session's own defaults reach the rig, not just the per-track "
        'overrides', () {
      // A track whose override is null follows the DEFAULT. Carrying the
      // overrides across a load without the default they override leaves that
      // track on whatever the app was last set to.
      final rig = rigFromBundle((
        session: const Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          tracks: [],
          recordTiming: RecordTiming.quarter,
          overdubDecay: 40,
          loopBars: 7,
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: const {},
      ));

      expect(rig.recordTiming, RecordTiming.quarter);
      expect(rig.overdubDecay, 40);
      expect(rig.loopBars, 7);
      expect(rig.loopBeats, 28);
      expect(rig.gridBeats, 28);
    });

    test('the recorded pair, the spans, both Audio & tempo vectors, the '
        'speed and the pitches reach the rig (#1179)', () {
      final pcm = Float32List(4);
      final rig = rigFromBundle((
        session: const Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 6,
          tempoBpm: 80,
          tempoSource: TempoSource.manual,
          recordedTempoBpm: 120,
          recordedLengthFrames: 4,
          defaultFollowTempo: false,
          trackFollowTempoOverrides: {0: true},
          defaultPitchMode: PitchMode.followsSpeed,
          trackPitchModeOverrides: {0: PitchMode.unchanged},
          defaultLoopQuantize: LoopQuantize(LoopQuantizeNote.eighth),
          trackLoopQuantizeOverrides: {0: LoopQuantize.off},
          trackMonitorThrough: {0: MonitorThrough.recording},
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
              spanFrames: 6,
              transposeSemitones: 7,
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
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
        },
      ));
      expect(rig.recordedTempoBpm, 120);
      expect(rig.recordedLengthFrames, 4);
      expect(rig.retimed, isTrue);
      expect(rig.tracks.single.spanFrames, 6);
      expect(rig.defaultFollowTempo, isFalse);
      expect(rig.trackFollowTempoOverrides, {0: true});
      expect(rig.defaultPitchMode, PitchMode.followsSpeed);
      expect(rig.trackPitchModeOverrides, {0: PitchMode.unchanged});
      expect(
        rig.defaultLoopQuantize,
        const LoopQuantize(LoopQuantizeNote.eighth),
      );
      expect(rig.trackLoopQuantizeOverrides, {0: LoopQuantize.off});
      expect(rig.trackMonitorThrough, {0: MonitorThrough.recording});
      expect(rig.speed, SpeedFactor.half);
      expect(rig.transposeBypass, isTrue);
      expect(rig.loopQuantizeBypass, isTrue);
      expect(rig.tracks.single.transposeSemitones, 7);
    });

    test('the lap each take was played on reaches the rig (#854)', () {
      final rig = rigFromBundle((
        session: const Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          tracks: [
            SessionTrack(
              channel: 1,
              multiple: 4,
              lengthFrames: 16,
              fadeAmount: 1,
              reversed: false,
              anchorLap: 2,
              lanes: [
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
            ),
          ],
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (1, 0): [RecordedSamples(Float32List(16))],
        },
      ));
      expect(rig.tracks.single.anchorLap, 2);
    });

    test("a manifest that names no defaults still carries the model's own, "
        'so a load RESETS rather than inherits', () {
      // The same posture the FX stages take: a fact the manifest does not
      // describe is reset on apply, never left as whatever the live rig had.
      final rig = rigFromBundle((
        session: const Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          tracks: [],
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: const {},
      ));

      expect(rig.recordTiming, RecordTiming.immediately);
      expect(rig.overdubDecay, 0);
    });

    Session sessionWithMonitor(SessionMonitor monitor) => Session(
      sampleRate: 48000,
      channels: 1,
      baseLengthFrames: 4,
      tracks: const [],
      monitors: [monitor],
    );

    test('an AUTO monitor comes back auto, not on', () {
      // The bug: the manifest's gate was a boolean, so `auto` — follow the
      // record arm — saved as "enabled" and reloaded as `on`, monitoring
      // unconditionally. An input the player set to open only while arming
      // came back open all the time.
      final rig = rigFromBundle((
        session: sessionWithMonitor(
          const SessionMonitor(
            input: 0,
            mode: 'auto',
            outputMask: 0x3,
            volume: 1,
            muted: false,
            encoded: '',
          ),
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: const {},
      ));

      expect(rig.monitors.single.mode, MonitorMode.auto);
    });

    test('an unknown current-schema monitor mode is rejected', () {
      expect(
        () => rigFromBundle((
          session: sessionWithMonitor(
            const SessionMonitor(
              input: 0,
              mode: 'sidechain-from-2027',
              outputMask: 0x3,
              volume: 1,
              muted: false,
              encoded: '',
            ),
          ),
          heardStems: const <(int, int), List<RecordedAudio>>{},
          laneStems: const {},
        )),
        throwsFormatException,
      );
    });

    test('decodes the v5 BUS stages into the rig, chain flags included', () {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      final bundle = (
        session: Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          tracks: [
            SessionTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              multiple: 1,
              lengthFrames: 4,
              lanes: [lane(0, 'track0_lane0_L0.wav')],
            ),
          ],
          trackChains: [
            SessionTrackChain(
              channel: 0,
              encoded: encodeFxChain(
                FxChainEnvelope(
                  chainEnabled: false,
                  entries: [BuiltInEffect(type: TrackEffectType.reverb)],
                ),
              ),
            ),
          ],
          outputChains: [
            SessionOutputChain(
              bus: 0,
              encoded: encodeFxChain(
                FxChainEnvelope(
                  entries: [BuiltInEffect(type: TrackEffectType.filter)],
                ),
              ),
            ),
          ],
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
        },
      );

      final rig = rigFromBundle(bundle);

      final track = rig.trackChains[0]!;
      expect(track.chainEnabled, isFalse);
      expect(
        (track.entries.single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
      expect(rig.outputChains[0]!.chainEnabled, isTrue);
      expect(
        (rig.outputChains[0]!.entries.single as BuiltInEffect).type,
        TrackEffectType.filter,
      );
    });

    test('a current Session with omitted bus chains maps empty stages '
        'and FX defaults', () {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      final bundle = (
        session: Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          tracks: [
            SessionTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              multiple: 1,
              lengthFrames: 4,
              lanes: [lane(0, 'track0_lane0_L0.wav')],
            ),
          ],
          // The FX decoder handles bare-array payloads independently of
          // the schema-8 manifest reader.
          laneChains: [
            SessionLaneChain(
              channel: 0,
              lane: 0,
              encoded: encodeTrackEffects([
                BuiltInEffect(type: TrackEffectType.drive),
              ]),
            ),
          ],
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
        },
      );

      final rig = rigFromBundle(bundle);

      expect(rig.trackChains, isEmpty);
      expect(rig.outputChains, isEmpty);
      // The lane it DID describe loads enabled at both levels, with no
      // inheritance marker — and no slot ids yet (the repository mints
      // those).
      final loop = rig.laneChains[(0, 0)]!;
      expect(loop.chainEnabled, isTrue);
      expect(loop.meta, isNull);
      final loopFx = loop.entries.single as BuiltInEffect;
      expect(loopFx.enabled, isTrue);
      expect(loopFx.slotId, isNull);
    });

    test('maps every lane that has a recording', () async {
      final l0 = Float32List.fromList([1, 1, 1, 1]);
      final l1 = Float32List.fromList([2, 2, 2, 2]);
      final bundle = (
        session: sessionWith([
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 4,
            lanes: [
              lane(0, 'track0_lane0_L0.wav'),
              lane(1, 'track0_lane1_L0.wav'),
            ],
          ),
        ]),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(l0)],
          (0, 1): [RecordedSamples(l1)],
        },
      );

      final rig = rigFromBundle(bundle);
      expect(rig.tracks, hasLength(1));
      expect(rig.tracks.single.lanes, hasLength(2));
      expect(await samplesOf(rig.tracks.single.lanes[0].live), l0);
      expect(await samplesOf(rig.tracks.single.lanes[1].live), l1);
    });

    test("carries each track's playback direction to the rig", () {
      final pcm = Float32List.fromList([1, 2, 3, 4]);
      final bundle = (
        session: sessionWith([
          for (final (channel, reversed) in [(0, true), (1, false)])
            SessionTrack(
              fadeAmount: 1,
              reversed: reversed,
              channel: channel,
              multiple: 1,
              lengthFrames: 4,
              lanes: [lane(0, 'track${channel}_lane0_L0.wav')],
            ),
        ]),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
          (1, 0): [RecordedSamples(pcm)],
        },
      );
      final rig = rigFromBundle(bundle);
      expect(
        [for (final t in rig.tracks) (t.channel, t.reversed)],
        [(0, true), (1, false)],
      );
    });

    test('maps a multi-lane track with per-lane overdub history', () {
      // Two lanes, each a 3-layer stack (undo 1, live, redo 1) — the per-lane
      // layer zip must keep each lane's ordered layers, history and counts.
      const history = TrackHistory([
        HistoryEntry(HistoryKind.layer),
        HistoryEntry(HistoryKind.layer),
      ], undoCount: 1);
      SessionLane historyLane(int index, List<String> files) => SessionLane(
        lane: index,
        volume: 1,
        muted: false,
        outputMask: 0x3,
        inputChannel: index,
        history: history,
        layers: [for (final f in files) SessionLayer(file: f)],
      );
      final l0 = [
        RecordedSamples(Float32List.fromList([1])),
        RecordedSamples(Float32List.fromList([2])),
        RecordedSamples(Float32List.fromList([3])),
      ];
      final l1 = [
        RecordedSamples(Float32List.fromList([4])),
        RecordedSamples(Float32List.fromList([5])),
        RecordedSamples(Float32List.fromList([6])),
      ];
      final heard1 = [
        null,
        RecordedSamples(Float32List.fromList([.5, -.5]), channels: 2),
        null,
      ];
      final bundle = (
        session: sessionWith([
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 1,
            lanes: [
              historyLane(0, ['t0_l0_L0.wav', 't0_l0_L1.wav', 't0_l0_L2.wav']),
              historyLane(1, ['t0_l1_L0.wav', 't0_l1_L1.wav', 't0_l1_L2.wav']),
            ],
          ),
        ]),
        // Lane 1's live image holds a heard image (#1713); lane 0 has none.
        heardStems: {(0, 1): heard1},
        laneStems: {(0, 0): l0, (0, 1): l1},
      );

      final rig = rigFromBundle(bundle);
      final lanes = rig.tracks.single.lanes;
      expect(lanes, hasLength(2));
      expect(lanes[0].heard, isEmpty);
      expect(lanes[1].heard, heard1);
      expect(lanes[1].heardAt(1), heard1[1]);
      expect(lanes[1].heardAt(0), isNull);
      expect(lanes[0].layers, l0);
      expect(lanes[0].history, history);
      expect(lanes[0].undoCount, 1);
      expect(lanes[0].redoCount, 1);
      expect(lanes[0].liveIndex, 1);
      expect(lanes[1].layers, l1);
      expect(lanes[1].undoCount, 1);
      expect(lanes[1].live, l1[1]);
    });

    test('keeps settings for recorded, empty, and dropped-audio tracks', () {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      final bundle = (
        session: Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 4,
          looperMode: LooperMode.band,
          primaryTrack: 0,
          recordTiming: RecordTiming.quarter,
          overdubDecay: 30,
          defaultOneShot: true,
          trackRecordTimingOverrides: const {
            0: RecordTiming.quarter,
            2: RecordTiming.bar,
          },
          trackOverdubDecayOverrides: const {0: 30, 2: 0},
          trackOneShotOverrides: const {0: true, 2: false},
          trackLengthPresetOverrides: const {0: 4, 2: 8},
          tracks: [
            SessionTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              multiple: 1,
              lengthFrames: 4,
              lanes: [lane(0, 'track0_lane0_L0.wav')],
            ),
            SessionTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 2,
              multiple: 1,
              lengthFrames: 4,
              lanes: [lane(0, 'track2_lane0_L0.wav')],
            ),
          ],
        ),
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(pcm)],
        },
      );
      final rig = rigFromBundle(bundle);
      expect(rig.tracks.single.channel, 0);
      expect(rig.looperMode, LooperMode.band);
      expect(rig.primaryTrack, 0);
      expect(rig.defaultOneShot, isTrue);
      expect(rig.trackRecordTimingOverrides, {
        0: RecordTiming.quarter,
        2: RecordTiming.bar,
      });
      expect(rig.trackOverdubDecayOverrides, {0: 30, 2: 0});
      expect(rig.trackOneShotOverrides, {0: true, 2: false});
      expect(rig.trackLengthPresetOverrides, {0: 4, 2: 8});
      expect(rig.trackOneShotOverrides.containsKey(1), isFalse);
    });

    test('drops a lane whose PCM is missing but keeps its siblings', () {
      final l0 = Float32List.fromList([1, 1, 1, 1]);
      final bundle = (
        session: sessionWith([
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 4,
            lanes: [
              lane(0, 'track0_lane0_L0.wav'),
              lane(1, 'track0_lane1_L0.wav'),
            ],
          ),
        ]),
        // Lane 1 has no recording.
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [RecordedSamples(l0)],
        },
      );

      final rig = rigFromBundle(bundle);
      expect(rig.tracks, hasLength(1));
      expect(rig.tracks.single.lanes, hasLength(1));
      expect(rig.tracks.single.lanes.single.lane, 0);
    });

    test('drops a track whose every lane is missing its PCM', () {
      final bundle = (
        session: sessionWith([
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 4,
            lanes: [lane(0, 'track0_lane0_L0.wav')],
          ),
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 1,
            multiple: 1,
            lengthFrames: 4,
            lanes: [lane(0, 'track1_lane0_L0.wav')],
          ),
        ]),
        // Only track 0 has recordings.
        heardStems: const <(int, int), List<RecordedAudio>>{},
        laneStems: <(int, int), List<RecordedAudio>>{
          (0, 0): [
            RecordedSamples(Float32List.fromList([1, 1, 1, 1])),
          ],
        },
      );

      final rig = rigFromBundle(bundle);
      expect(rig.tracks, hasLength(1));
      expect(rig.tracks.single.channel, 0);
    });
  });

  group('New session (plan D9)', () {
    String chain(TrackEffectType type) =>
        encodeFxChain(FxChainEnvelope(entries: [BuiltInEffect(type: type)]));

    // Every field away from its default, every override map included, so a
    // field New session forgot to carry reads its default and differs.
    final full = Session(
      name: 'Evening loop',
      sampleRate: 44100,
      channels: 2,
      baseLengthFrames: 96000,
      tracks: const [
        SessionTrack(
          channel: 2,
          multiple: 2,
          lengthFrames: 96000,
          fadeAmount: 0.5,
          reversed: true,
          lanes: [
            SessionLane(
              lane: 0,
              volume: 0.8,
              muted: true,
              outputMask: 0x3,
              inputChannel: 1,
              layers: [SessionLayer(file: 'track2_lane0_L0.wav')],
              history: TrackHistory.none,
            ),
          ],
        ),
      ],
      laneChains: [
        SessionLaneChain(
          channel: 2,
          lane: 0,
          encoded: chain(TrackEffectType.drive),
        ),
      ],
      monitors: [
        SessionMonitor(
          input: 1,
          mode: 'on',
          outputMask: 0x3,
          volume: 0.7,
          muted: true,
          encoded: chain(TrackEffectType.reverb),
        ),
      ],
      trackChains: [
        SessionTrackChain(channel: 3, encoded: chain(TrackEffectType.delay)),
      ],
      outputChains: [
        SessionOutputChain(bus: 1, encoded: chain(TrackEffectType.drive)),
      ],
      allTracksChain: chain(TrackEffectType.reverb),
      tempoBpm: 96,
      tempoSource: TempoSource.tapped,
      tsNum: 7,
      tsDen: 8,
      quantizeDiv: GridDivision.half,
      loopBars: 4,
      recordTiming: RecordTiming.bar,
      overdubDecay: 30,
      clickMode: ClickMode.rec,
      clickOutputMask: 0x4,
      clickVolume: 0.5,
      countInBars: 2,
      looperMode: LooperMode.sync,
      primaryTrack: 2,
      rhythmTracks: const {1, 2},
      defaultOneShot: true,
      defaultLengthPresetBars: 8,
      defaultFadeDurationMs: 2000,
      trackFadeDurationOverrides: const {1: 6000},
      defaultFadePasses: 2,
      trackFadePassOverrides: const {1: 0.5},
      trackRecordTimingOverrides: const {2: RecordTiming.loopStart},
      trackOverdubDecayOverrides: const {3: 50},
      trackOneShotOverrides: const {4: true},
      trackLengthPresetOverrides: const {5: 2},
      trackLevels: const {0: 0.5},
      trackPans: const {1: -0.25},
      laneInputs: const {(1, 0): 2},
      laneOutputs: const {(1, 0): 1},
      laneCounts: const {1: 2},
      syncTempo: false,
      recDub: true,
      autoRecord: true,
      inputPans: const {0: 0.5},
      outputSetup: const SessionOutputSetup(level: {0: 0.5}),
      backing: const SessionBacking(level: 0.5, pan: 0.25, outputMask: 0x3),
      clickPan: -0.5,
      recordedTempoBpm: 90,
      recordedLengthFrames: 96000,
      defaultFollowTempo: false,
      trackFollowTempoOverrides: const {1: true},
      defaultPitchMode: PitchMode.followsSpeed,
      trackPitchModeOverrides: const {2: PitchMode.unchanged},
      defaultLoopQuantize: const LoopQuantize(
        LoopQuantizeNote.sixteenth,
        amount: 80,
      ),
      trackLoopQuantizeOverrides: const {3: LoopQuantize.off},
      trackMonitorThrough: const {1: MonitorThrough.armed},
      speed: SpeedFactor.twice,
      transposeBypass: true,
      loopQuantizeBypass: true,
      instruments: const SessionInstruments(
        tombstones: [SessionTombstone(slot: 0, name: 'Keys')],
      ),
      trackNames: const {0: 'Guitar'},
    );

    test('the source session sets every manifest field away from its '
        'default', () {
      // A field added to Session shows up here first: name it in this
      // list, set it away from its default above, and write its New session
      // fate into Session.forNewLoop.
      final source = full.toJson();
      expect(source.keys.toSet(), {
        'version',
        'name',
        'sampleRate',
        'channels',
        'baseLengthFrames',
        'tracks',
        'laneChains',
        'monitors',
        'trackChains',
        'outputChains',
        'allTracksChain',
        'tempoBpm',
        'tempoSource',
        'tsNum',
        'tsDen',
        'quantizeDiv',
        'loopBars',
        'loopBeats',
        'recordTiming',
        'overdubDecay',
        'clickMode',
        'clickOutputMask',
        'clickVolume',
        'countInBars',
        'looperMode',
        'primaryTrack',
        'rhythmTracks',
        'defaultOneShot',
        'defaultLengthPresetBars',
        'defaultFadeDurationMs',
        'trackFadeDurationOverrides',
        'defaultFadePasses',
        'trackFadePassOverrides',
        'trackRecordTimingOverrides',
        'trackOverdubDecayOverrides',
        'trackOneShotOverrides',
        'trackLengthPresetOverrides',
        'trackPans',
        'trackLevels',
        'laneInputs',
        'laneOutputs',
        'laneCounts',
        'syncTempo',
        'recDub',
        'autoRecord',
        'inputSetup',
        'outputSetup',
        'backing',
        'clickPan',
        'recordedTempoBpm',
        'recordedLengthFrames',
        'defaultFollowTempo',
        'trackFollowTempoOverrides',
        'defaultPitchMode',
        'trackPitchModeOverrides',
        'defaultLoopQuantize',
        'trackLoopQuantizeOverrides',
        'trackMonitorThrough',
        'instruments',
        'trackNames',
        'speed',
        'transposeBypass',
        'loopQuantizeBypass',
      });
      final defaults = const Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 0,
        tracks: [],
      ).toJson();
      for (final key in source.keys.where((k) => k != 'version')) {
        expect(
          jsonEncode(source[key]),
          isNot(jsonEncode(defaults[key])),
          reason: '$key is at its default',
        );
      }
    });

    test('keeps every field and drops exactly the tracks, the grid, the '
        'crown, the recorded tempo and length, the speed, the Transpose '
        'and Quantize bypasses, and the name', () {
      final source = full.toJson();
      final expected = {
        for (final entry in source.entries)
          if (entry.key != 'name') entry.key: entry.value,
        'tracks': <Object?>[],
        'baseLengthFrames': 0,
        'loopBars': 0,
        'loopBeats': 0,
        'primaryTrack': -1,
        'recordedTempoBpm': 0.0,
        'recordedLengthFrames': 0,
        'speed': 'normal',
        'transposeBypass': false,
        'loopQuantizeBypass': false,
      };

      expect(jsonEncode(full.forNewLoop().toJson()), jsonEncode(expected));
    });

    test('rigForNewLoop is the empty rig with every setting and chain', () {
      final rig = rigForNewLoop(full);

      expect(rig.tracks, isEmpty);
      expect(rig.baseLengthFrames, 0);
      expect(rig.loopBars, 0);
      expect(rig.primaryTrack, -1);
      // The rest is what an Open of the same session applies.
      final opened = rigFromBundle((
        session: full,
        laneStems: const {},
        heardStems: const {},
      ));
      expect(rig.tempoBpm, 96);
      expect(rig.tempoSource, opened.tempoSource);
      expect((rig.tsNum, rig.tsDen), (7, 8));
      expect(rig.looperMode, LooperMode.sync);
      expect(rig.rhythmTracks, {1, 2});
      expect(rig.recordTiming, opened.recordTiming);
      expect(rig.clickMode, ClickMode.rec);
      expect(rig.countInBars, 2);
      expect(rig.trackLevels, opened.trackLevels);
      expect(rig.trackPans, opened.trackPans);
      expect(rig.laneInputs, opened.laneInputs);
      expect(rig.laneOutputs, opened.laneOutputs);
      expect(rig.laneCounts, opened.laneCounts);
      expect(rig.inputPans, {0: 0.5});
      expect(rig.outputSetup, opened.outputSetup);
      expect(rig.laneChains.keys, [(2, 0)]);
      expect(rig.monitors.single.input, 1);
      expect(rig.trackChains.keys, [3]);
      expect(rig.outputChains.keys, [1]);
      expect(rig.allTracksChain, opened.allTracksChain);
    });

    test('rigForNewLoop without the setup has no chains and no tempo', () {
      final rig = rigForNewLoop(full, keepSetup: false);

      expect(rig.tempoBpm, 0);
      expect(rig.tempoSource, TempoSource.none);
      expect(rig.laneChains, isEmpty);
      expect(rig.trackChains, isEmpty);
      expect(rig.outputChains, isEmpty);
      expect((rig.tsNum, rig.tsDen), (7, 8));
      expect(rig.monitors.single.input, 1);
    });
  });

  group("rigForNewLoop with a template's inputs (SEG-280)", () {
    const live = Session(
      sampleRate: 48000,
      channels: 4,
      baseLengthFrames: 0,
      tracks: [],
      // Track 1 records three inputs into outputs of its own, track 6 one.
      laneInputs: {(0, 0): 3, (0, 1): 2, (0, 2): 1, (5, 0): 2},
      laneOutputs: {(0, 0): 12, (0, 1): 3, (5, 0): 12},
      laneCounts: {0: 3, 5: 1},
    );
    const template = NewLoopTemplate(
      trackChains: {},
      names: {},
      trackInputs: {
        0: [0, 1],
        3: [1],
      },
    );

    for (final keep in [true, false]) {
      test('its tracks record exactly those, to the outputs of their first '
          'lane, and the others stay (keepSetup: $keep)', () {
        final rig = rigForNewLoop(live, template: template, keepSetup: keep);

        expect(rig.laneInputs, {(0, 0): 0, (0, 1): 1, (3, 0): 1, (5, 0): 2});
        expect(rig.laneCounts, {0: 2, 3: 1, 5: 1});
        expect(rig.laneOutputs, {(0, 0): 12, (0, 1): 12, (5, 0): 12});
      });
    }

    test('a template with no inputs leaves them as they are', () {
      final rig = rigForNewLoop(
        live,
        template: const NewLoopTemplate(trackChains: {}, names: {}),
      );

      expect(rig.laneInputs, live.laneInputs);
      expect(rig.laneCounts, live.laneCounts);
      expect(rig.laneOutputs, live.laneOutputs);
    });
  });

  group('instruments (#1197 D7)', () {
    const copy = InstrumentsWorkingCopy(
      instruments: [
        Instrument(
          id: 'a-0',
          slot: 0,
          name: 'Bass',
          sound: PatchSound(id: 'synth-bass', params: [30, 55, 70]),
          keys: ComputerKeys(
            enabled: true,
            mappings: [
              KeyMapping(key: 'A', notes: [36]),
            ],
          ),
        ),
        Instrument(
          id: 'a-1',
          slot: 2,
          name: 'Pad',
          sound: PatchSound(
            id: 'a sound this build lacks',
            params: [42, 60, 72.5],
          ),
          midi: MidiNoteInput(
            enabled: true,
            deviceId: 'usb:1234',
            channel: 2,
            low: 48,
            high: 84,
            remaps: [
              NoteRemap(
                trigger: RemapTrigger.controller,
                number: 64,
                channel: 2,
                notes: [60, 64, 67],
              ),
              NoteRemap(trigger: RemapTrigger.note, number: 36, notes: [48]),
            ],
          ),
          buttonNotes: [48, 55, 64],
        ),
        // A Live device's sound (SEG-109): its values, not the preset file.
        Instrument(
          id: 'a-2',
          slot: 3,
          name: 'Drift bass',
          sound: AbletonSound(
            device: 'Drift',
            presetName: 'Bass One',
            values: {'Filter_Frequency': 640, 'Oscillator1_Type': 4},
          ),
        ),
        Instrument(
          id: 'a-3',
          slot: 4,
          name: 'Glass',
          sound: AbletonSound(
            device: 'A device this build lacks',
            presetName: 'Glass',
            values: {},
          ),
        ),
        // A rack's sound keeps its wavetables, samples, effects and what it
        // plays side by side.
        Instrument(
          id: 'a-4',
          slot: 5,
          name: 'Rack',
          sound: AbletonSound(
            device: 'InstrumentVector',
            presetName: 'Rack',
            values: {'Volume': 1},
            wavetables: ['Wavetables/Test/Ramp.wav'],
            zones: [
              SampleZone(
                place: 'Samples/Test/Click.wav',
                values: {'RootKey': 60},
              ),
            ],
            effects: [
              AbletonEffect(device: 'Saturator', values: {'PreDrive': 6}),
            ],
            chains: [
              AbletonChain(
                sound: AbletonSound(
                  device: 'Drift',
                  presetName: 'Kick',
                  values: {'Volume': 1},
                ),
                noteEffects: [
                  AbletonEffect(device: 'MidiPitcher', values: {'Pitch': 12}),
                ],
                rests: ChainRests(modulation: 0.5, pressure: 0, slide: 1),
                pad: ChainPad(note: 36, plays: 60, choke: 1),
                output: 0,
                sends: [0, 0.5],
              ),
              AbletonChain(
                sound: AbletonSound(
                  device: 'Drift',
                  presetName: 'Low',
                  values: {},
                ),
                keys: ChainRange(high: 59, fadeHigh: 48),
                velocities: ChainRange(low: 2, fadeLow: 40),
              ),
            ],
            returns: [
              AbletonReturn(
                effects: [
                  AbletonEffect(
                    device: 'Hybrid',
                    values: {'On': 1},
                    samples: ['Samples/Test/Room.wav'],
                  ),
                ],
                output: 1,
                sends: [0, 0.25],
              ),
              AbletonReturn(),
            ],
          ),
        ),
      ],
      tombstones: [Tombstone(slot: 1, name: 'Electric keys')],
    );

    test('a working copy maps to the manifest and back, every field', () {
      final manifest = sessionInstrumentsOf(copy);
      expect(manifest.definitions.map((i) => i.slot), [0, 2, 3, 4, 5]);
      expect(
        manifest.definitions[2].sound,
        const SessionAbletonSound(
          device: 'Drift',
          preset: 'Bass One',
          values: {'Filter_Frequency': 640, 'Oscillator1_Type': 4},
        ),
      );
      expect(manifest.definitions[1].midi.remaps.first.trigger, 'controller');
      expect(manifest.tombstones.single.name, 'Electric keys');
      final reread = SessionInstruments.fromJson(
        jsonDecode(jsonEncode(manifest.toJson())),
      );
      expect(instrumentsFromSession(reread), copy);
      // The manifest spells each definition as the working copy stores it.
      expect(
        jsonEncode(manifest.toJson()['definitions']),
        jsonEncode(copy.toJson()['instruments']),
      );
    });

    test('a recalled copy is in slot order', () {
      final recalled = instrumentsFromSession(
        SessionInstruments(
          definitions: sessionInstrumentsOf(copy).definitions.reversed.toList(),
        ),
      );
      expect(recalled.instruments.map((i) => i.slot), [0, 2, 3, 4, 5]);
    });
  });
}
