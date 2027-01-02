import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_assignments.dart';
import 'package:segno/control/binding/owned_value_control.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

class _PedalSetupStore extends FakeKeyValueStore {
  bool refuseSetup = false;
  bool refuseBindings = false;
  bool failAfterSetupWrite = false;
  String? refuseSetupValue;
  Completer<void>? setupReadGate;
  Completer<void>? setupReadSampled;

  @override
  Future<String?> getString(String key) async {
    final value = await super.getString(key);
    if (key == 'pedal.setup' && setupReadGate != null) {
      final sampled = setupReadSampled;
      if (sampled != null && !sampled.isCompleted) sampled.complete();
      await setupReadGate!.future;
    }
    return value;
  }

  @override
  Future<void> setString(String key, String value) async {
    if (refuseSetup && key == 'pedal.setup') {
      throw Exception('pedal setup storage refused');
    }
    if (refuseBindings && key == 'pedal.bindings') {
      throw Exception('pedal bindings storage refused');
    }
    if (key == 'pedal.setup' && value == refuseSetupValue) {
      throw StateError('pedal setup checkpoint restoration refused');
    }
    await super.setString(key, value);
    if (failAfterSetupWrite && key == 'pedal.setup') {
      failAfterSetupWrite = false;
      throw StateError('pedal setup write failed after storage');
    }
  }
}

/// One connected MIDI input whose CC messages a test pushes by hand.
class _Midi extends MidiDeviceRepository {
  new(SettingsRepository settings)
    : super(
        captures: null,
        loadSavedDevice: settings.loadMidiDevice,
        saveSavedDevice: settings.saveMidiDevice,
        pollInterval: Duration.zero,
      );

  final inputs = StreamController<MidiInputMessage>.broadcast();

  MidiInputSession get session => const MidiInputSession('test-midi', 1);

  @override
  Map<String, MidiInputSession> get sessions => {session.device: session};

  @override
  Stream<MidiInputMessage> get messages => inputs.stream;

  void push(int id, int value) => inputs.add(
    MidiInputMessage(
      session,
      RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: id,
        value: value,
      ),
    ),
  );

  @override
  Future<void> dispose() async {
    await inputs.close();
    await super.dispose();
  }
}

LooperState _stateWith(
  List<Track> tracks, {
  int masterLengthFrames = 48000,
  int sampleRate = 48000,
  bool countingIn = false,
  LooperMode looperMode = LooperMode.multi,
  int songQueuedTrack = -1,
  double songQueueProgress = 0,
  bool songQueueRecord = false,
  int primaryTrack = -1,
}) => LooperState(
  transport: TransportState(
    deviceRunning: true,
    masterLengthFrames: masterLengthFrames,
    countingIn: countingIn,
    looperMode: looperMode,
    primaryTrack: primaryTrack,
    primaryDesignation: primaryTrack,
    songQueuedTrack: songQueuedTrack,
    songQueueProgress: songQueueProgress,
    songQueueRecord: songQueueRecord,
  ),
  tracks: tracks,
  status: EngineStatus(sampleRate: sampleRate),
);

List<Track> _emptyTracks([int count = 8]) => [
  for (var i = 0; i < count; i++) Track(channel: i),
];

List<Track> _tracksWith(List<Track> overrides) => [
  for (var i = 0; i < 8; i++)
    overrides.firstWhere(
      (t) => t.channel == i,
      orElse: () => Track(channel: i),
    ),
];

/// The ONE control-surface interpreter, tested over mocked engine truth: the
/// intent methods (shared by keyboard / on-screen surfaces), the stored-
/// intent invalidation reducer, and the pedal I/O it owns through
/// [PedalRepository] — footswitch decode in, projected LED frames out.
void main() {
  /// Completes when [repository] reaches a status [matches] accepts.
  ///
  /// `ControlCubit` fires `arm()`/`disarm()` and forgets them, and both write
  /// to the filesystem — so how many turns of the event queue they take is a
  /// property of the machine, not of the code. Pumping the queue (or waiting
  /// out a long-press and pumping) and then reading `armedDirectory` is a
  /// race these tests lost under load and under a reordered run.
  ///
  /// Bounded, because `arm()` has two paths that return without emitting at
  /// all — an idempotent re-arm, and the rollback when the engine refuses. An
  /// unbounded wait there is a thirty-second stall pointing at a stream; this
  /// is a prompt failure naming what never happened.
  Future<void> awaitStatusWhere(
    PerformanceRepository repository,
    bool Function(PerformanceCaptureStatus) matches, {
    String what = 'the expected status',
  }) => repository.captureStatus
      .firstWhere(matches)
      .timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError('never reached $what'),
      );

  /// Completes when [repository] reaches exactly [status].
  Future<void> awaitStatus(
    PerformanceRepository repository,
    PerformanceCaptureStatus status,
  ) =>
      awaitStatusWhere(repository, (value) => value == status, what: '$status');

  group('ControlCubit', () {
    late _MockLooperRepository looper;
    late StreamController<LooperState> looperStates;
    late StreamController<int> monitorChanges;
    late StreamController<int> monitorParamChanges;
    late StreamController<void> rigReplaced;
    late SettingsRepository settings;
    late _PedalSetupStore setupStore;
    late FakePedalLink transport;
    late PedalRepository pedal;
    late PerformanceRepository performance;
    late FakeAudioEngine performanceEngine;
    late ControlCubit cubit;
    late SessionControls sessions;
    late RecordingLog recordedLog;
    late bool takeIsLocked;
    late Directory tempDir;
    late DateTime clock;

    /// A recorder that answers [cubit]'s performance requests, as in the app.
    PerformanceRecorderCubit wireRecorder({
      StorageRepository? storage,
      StorageDestination destination = const StorageDestination.internal(),
      int? freeBytes,
    }) {
      final recorder = PerformanceRecorderCubit(
        performance: performance,
        now: () => clock,
        freeSpaceBytes: (_) async => freeBytes,
        storage: storage,
        destination: () => destination,
      );
      addTearDown(recorder.close);
      final toggles = answerPerformanceToggles(cubit, recorder);
      addTearDown(toggles.cancel);
      return recorder;
    }

    /// The repository's remembered Track-chain intent, stubbed as real state
    /// (absence == enabled) so a stomp's read-modify-write behaves like the
    /// live repository rather than a frozen `true`.
    late Map<int, bool> chainEnabled;

    /// The Track-stage chains the repository reports per channel.
    late Map<int, List<TrackEffect>> trackChains;

    /// Publishes [tracks] as engine truth: both the pull (`looper.state`) and
    /// the push (the cubit's reducer subscription) see the same snapshot.
    void setEngine(
      List<Track> tracks, {
      LooperMode looperMode = LooperMode.multi,
      int songQueuedTrack = -1,
      bool songQueueRecord = false,
      int primaryTrack = -1,
    }) {
      final state = _stateWith(
        tracks,
        looperMode: looperMode,
        songQueuedTrack: songQueuedTrack,
        songQueueRecord: songQueueRecord,
        primaryTrack: primaryTrack,
      );
      when(() => looper.state).thenReturn(state);
      looperStates.add(state);
    }

    setUp(() async {
      takeIsLocked = false;
      looper = _MockLooperRepository();
      registerFallbackValue(<FxControlReach>[]);
      when(() => looper.fxReachFits(any())).thenReturn(true);
      registerFallbackValue(const FxAddress(stage: FxStage.track));
      when(() => looper.fxChainHeld(any())).thenReturn(false);
      when(() => looper.sessionRevision).thenReturn(0);
      when(() => looper.bounceRevision).thenReturn(0);
      when(() => looper.refusalNotices).thenReturn(0);
      when(() => looper.mixGeneration).thenReturn(0);
      when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
      when(() => looper.laneCount(any())).thenReturn(1);
      final laneMutes = <(int, int), bool>{};
      when(() => looper.laneMuted(any(), any())).thenAnswer(
        (call) =>
            laneMutes[(
              call.positionalArguments[0] as int,
              call.positionalArguments[1] as int,
            )] ??
            false,
      );
      when(() => looper.laneEffects(any(), any())).thenReturn(const []);
      when(() => looper.laneChainEnabled(any(), any())).thenReturn(true);
      when(() => looper.laneChainInheritedFrom(any(), any()))
          .thenReturn(const []);

      when(() => looper.mixSettingsSettled).thenReturn(true);

      when(() => looper.mixRecoveryRequired).thenReturn(false);
      when(() => looper.recordingInputsLocked(any())).thenReturn(false);

      when(() => looper.mixSettingsFailures)
          .thenAnswer((_) => const Stream.empty());
      when(() => looper.fxRecipesSettled).thenReturn(true);
      when(() => looper.fxReplayConfirmed)
          .thenAnswer((_) => const Stream.empty());
      when(() => looper.lengthSettingsSettled).thenReturn(true);
      when(() => looper.recordLengthCaptureLocked).thenAnswer(
        (_) => looper.state.tracks.any((track) => track.isCapturing),
      );
      when(() => looper.recordTimingCaptureLocked).thenAnswer(
        (_) => looper.state.tracks.any((track) => track.isCapturing),
      );
      when(() => looper.recordTimingSettingsSettled).thenReturn(true);
      when(() => looper.recordStartCaptureLocked).thenAnswer(
        (_) => looper.state.tracks.any((track) => track.isCapturing),
      );
      when(() => looper.recordStartSettingsSettled).thenReturn(true);
      when(() => looper.clickModeCaptureLocked).thenAnswer(
        (_) => looper.state.tracks.any((track) => track.isCapturing),
      );
      when(() => looper.clickModeSettled).thenReturn(true);
      when(() => looper.sessionTransport)
          .thenAnswer((_) => looper.state.transport);
      when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
      when(
        () => looper.settleFxRecipes(
          waitForCallback: true,
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) async => EngineResult.ok);
      looperStates = StreamController<LooperState>.broadcast(sync: true);
      setupStore = _PedalSetupStore();
      settings = SettingsRepository(store: setupStore);
      transport = FakePedalLink();
      pedal = PedalRepository(transport);
      transport.hello();
      await pumpEventQueue();
      when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
      monitorChanges = StreamController<int>.broadcast();
      monitorParamChanges = StreamController<int>.broadcast();
      rigReplaced = StreamController<void>.broadcast();
      when(() => looper.monitorChanges)
          .thenAnswer((_) => monitorChanges.stream);
      when(() => looper.monitorParamChanges)
          .thenAnswer((_) => monitorParamChanges.stream);
      when(() => looper.rigReplaced).thenAnswer((_) => rigReplaced.stream);
      when(() => looper.allMonitors()).thenReturn(const {});
      when(() => looper.allLaneChains()).thenReturn(const {});
      when(() => looper.allTracksEffects).thenReturn(const []);
      when(() => looper.inputChainRests(any())).thenReturn(false);
      when(() => looper.outputEffects(any())).thenReturn(const []);
      when(() => looper.masterGain).thenReturn(1);
      when(() => looper.clearAll(any())).thenReturn(EngineResult.ok);
      when(() => looper.undoClearAll()).thenReturn(EngineResult.ok);
      when(() => looper.cancelCountIn()).thenReturn(EngineResult.ok);
      when(() => looper.recordRetryPending(any())).thenReturn(false);
      for (final stub in [
        () => looper.record(channel: any(named: 'channel')),
        () => looper.record(
          channel: any(named: 'channel'),
          resume: any(named: 'resume'),
        ),
        () => looper.undo(channel: any(named: 'channel')),
        () => looper.redo(channel: any(named: 'channel')),
        () => looper.clear(channel: any(named: 'channel')),
        () => looper.play(channel: any(named: 'channel')),
        () => looper.stopTrack(channel: any(named: 'channel')),
        () => looper.spareTail(
          channel: any(named: 'channel'),
          following: any(named: 'following'),
        ),
        () => looper.stopRecordControl(channel: any(named: 'channel')),
        () => looper.stopRecordPark(
          channel: any(named: 'channel'),
          following: any(named: 'following'),
        ),
      ]) {
        when(stub).thenReturn(EngineResult.ok);
      }
      when(
        () => looper.setMute(
          muted: any(named: 'muted'),
          channel: any(named: 'channel'),
          byStop: any(named: 'byStop'),
        ),
      ).thenAnswer((call) {
        laneMutes[(call.namedArguments[#channel] as int, 0)] =
            call.namedArguments[#muted] as bool;
        return EngineResult.ok;
      });
      when(() => looper.trackMuted(any())).thenAnswer((call) {
        final channel = call.positionalArguments.first as int;
        return looper.state.tracks[channel].muted;
      });
      when(() => looper.setMasterGain(any())).thenReturn(EngineResult.ok);
      when(() => looper.cancelArm(channel: any(named: 'channel')))
          .thenReturn(EngineResult.ok);
      when(() => looper.finalizeTake(channel: any(named: 'channel')))
          .thenReturn(EngineResult.ok);

      chainEnabled = <int, bool>{};
      when(() => looper.trackChainEnabled(any())).thenAnswer(
        (call) => chainEnabled[call.positionalArguments.first as int] ?? true,
      );
      when(
        () => looper.setTrackChainEnabled(
          channel: any(named: 'channel'),
          enabled: any(named: 'enabled'),
        ),
      ).thenAnswer((call) {
        chainEnabled[call.namedArguments[#channel] as int] =
            call.namedArguments[#enabled] as bool;
        return EngineResult.ok;
      });
      // Which channels actually HAVE a Track-stage chain. Empty by default —
      // a sweep must leave a chain-less track alone, so tests that want one
      // flipped have to give it a chain first.
      trackChains = <int, List<TrackEffect>>{};
      when(() => looper.trackEffects(any())).thenAnswer(
        (call) =>
            trackChains[call.positionalArguments.first as int] ??
            const <TrackEffect>[],
      );
      // Which channels the rig has a Track-stage chain on at all — what the
      // binding resolver consults to tell an absent chain (a stale target)
      // from a configured-but-empty one.
      when(() => looper.allTrackChains()).thenAnswer(
        (_) => {
          for (final channel in trackChains.keys)
            channel: const FxChainEnvelope(),
        },
      );
      when(
        () => looper.setTrackEffectEnabled(
          channel: any(named: 'channel'),
          index: any(named: 'index'),
          enabled: any(named: 'enabled'),
        ),
      ).thenAnswer((call) {
        final channel = call.namedArguments[#channel] as int;
        final index = call.namedArguments[#index] as int;
        final chain = trackChains[channel];
        if (chain == null || index < 0 || index >= chain.length) {
          return EngineResult.invalid;
        }
        trackChains[channel] = List<TrackEffect>.of(chain)
          ..[index] = (chain[index] as BuiltInEffect).copyWith(
            enabled: call.namedArguments[#enabled] as bool,
          );
        return EngineResult.ok;
      });

      tempDir = Directory.systemTemp.createTempSync('segno_control_cubit');
      clock = DateTime(2026, 7, 6, 14, 30, 15);
      performance = PerformanceRepository(
        bootId: () => '',
        guards: GuardRegistry(),
        engine: performanceEngine = FakeAudioEngine(),
        exportsRoot: () async => tempDir.path,
        now: () => clock,
        storageIo: fakeStorageIo,
      );
      // Every emit projects a frame from the repository snapshot, so the
      // snapshot has to exist before the first one; setEngine() re-stubs it.
      when(() => looper.state).thenReturn(_stateWith(_emptyTracks()));
      final ownedFade = testFadeSettings();
      recordedLog = RecordingLog();
      sessions = SessionControls();
      cubit = ControlCubit(
        sessions: sessions,
        log: recordedLog.sink,
        fxPersistence: FxChainPersistence(looper: looper),
        looper: looper,
        mixSettings: testMixSettings(looper),
        pedal: pedal,
        settings: settings,
        performance: performance,
        takeLocked: () => takeIsLocked,
        fadeSettings: ownedFade,
        ownedValues: OwnedValuePort(
          looper: looper,
          clickVolume: FakeClickVolumeControl(),
          clickMode: FakeClickModeControl(),
          recordStart: FakeRecordStartControl(),
          decay: FakeDecayControl(),
          oneShot: FakeOneShotControl(),
          recordLength: FakeRecordLengthControl(),
          recordTiming: FakeRecordTimingControl(),
          fade: ownedFade,
        ),
        tunerSettings: TunerSettings(settings: settings),
      );
      setEngine(_emptyTracks());
    });

    tearDown(() async {
      if (!cubit.isClosed) await cubit.close();
      await pedal.dispose();
      await looperStates.close();
      await monitorChanges.close();
      await monitorParamChanges.close();
      await rigReplaced.close();
      performance.dispose();
      tempDir.deleteSync(recursive: true);
    });

    group('the rig in its state', () {
      const address = FxAddress(stage: FxStage.track);
      const input = FxAddress(stage: FxStage.input);
      final drive = BuiltInEffect(type: TrackEffectType.drive, slotId: 'd-1');

      /// Gives input 0 a monitor whose chain is [effects], unannounced.
      void monitorWith(List<TrackEffect> effects) {
        when(() => looper.allMonitors())
            .thenReturn({0: const InputMonitor(input: 0)});
        when(() => looper.monitorEffects(0)).thenReturn(effects);
      }

      test('follows a chain the looper announces', () {
        expect(cubit.state.rig.chainEntriesAt(address), isNull);
        trackChains[0] = [drive];
        setEngine(
          _tracksWith([
            Track(effects: [drive]),
          ]),
        );
        expect(cubit.state.rig.chainEntriesAt(address), [drive]);
        expect(
          cubit.state.rig.bindingTargets,
          contains(const FxSlotTarget(address: address, slotId: 'd-1')),
        );
        expect(
          cubit.state.rig.bindingResolves(
            const FxSlotTarget(address: address, slotId: 'd-1'),
          ),
          isTrue,
        );
      });

      test('a LooperState that changes nothing the rig reads leaves it', () {
        final before = cubit.state.rig;
        trackChains[0] = [drive];
        setEngine(_emptyTracks());
        expect(cubit.state.rig, same(before));
      });

      test('a fader move leaves the rig', () {
        final before = cubit.state.rig;
        setEngine(_tracksWith(const [Track(volume: 0.3, pan: -0.5)]));
        expect(cubit.state.rig, same(before));
      });

      test('follows an input chain the looper announces', () async {
        monitorWith([drive]);
        monitorChanges.add(0);
        await pumpEventQueue();
        expect(cubit.state.rig.chainEntriesAt(input), [drive]);
      });

      test('does not listen for input parameter writes', () {
        expect(monitorParamChanges.hasListener, isFalse);
      });

      group('re-reads on a change to what it is read from', () {
        const silent = FxAddress(stage: FxStage.track, index: 5);

        /// A LooperState carrying only the parts the rig is read from.
        LooperState rigState({
          List<Track>? tracks,
          Map<int, FxChainEnvelope> outputChains = const {},
          FxChainEnvelope allTracksChain = const FxChainEnvelope(),
          int outputBusCount = 1,
          InputSetup inputSetup = const InputSetup.empty(),
          Map<int, int> laneCounts = const {},
          int inputChannels = 2,
          int excludedInputMask = 0,
          int mixGeneration = 0,
        }) => LooperState(
          transport: const TransportState(deviceRunning: true),
          tracks: tracks ?? _emptyTracks(),
          outputChains: outputChains,
          allTracksChain: allTracksChain,
          outputBusCount: outputBusCount,
          inputSetup: inputSetup,
          laneCounts: laneCounts,
          status: EngineStatus(
            sampleRate: 48000,
            inputChannels: inputChannels,
            excludedInputMask: excludedInputMask,
          ),
          mixGeneration: mixGeneration,
        );

        void publish(LooperState state) {
          when(() => looper.state).thenReturn(state);
          looperStates.add(state);
        }

        /// Publishes [changed] after a chain the looper did not announce:
        /// the rig shows that chain only when [changed] re-read it.
        bool rereads(LooperState changed, {LooperState? from}) {
          publish(from ?? rigState());
          trackChains[5] = [drive];
          publish(changed);
          return cubit.state.rig.chainEntriesAt(silent) != null;
        }

        test('the tracks there are', () {
          expect(rereads(rigState(tracks: _emptyTracks(7))), isTrue);
        });

        test("a track's take state", () {
          expect(
            rereads(
              rigState(
                tracks: _tracksWith(const [Track(state: TrackState.playing)]),
              ),
            ),
            isTrue,
          );
        });

        test("a track's chain", () {
          expect(
            rereads(
              rigState(
                tracks: _tracksWith([
                  Track(effects: [drive]),
                ]),
              ),
            ),
            isTrue,
          );
        });

        test("a track's chain power", () {
          expect(
            rereads(
              rigState(tracks: _tracksWith(const [Track(chainEnabled: false)])),
            ),
            isTrue,
          );
        });

        test("a lane's chain", () {
          expect(
            rereads(
              rigState(
                tracks: _tracksWith([
                  Track(
                    lanes: [
                      Lane(effects: [drive]),
                    ],
                  ),
                ]),
              ),
              from: rigState(
                tracks: _tracksWith(const [
                  Track(lanes: [Lane()]),
                ]),
              ),
            ),
            isTrue,
          );
        });

        test("a lane's chain power", () {
          expect(
            rereads(
              rigState(
                tracks: _tracksWith(const [
                  Track(lanes: [Lane(chainEnabled: false)]),
                ]),
              ),
              from: rigState(
                tracks: _tracksWith(const [
                  Track(lanes: [Lane()]),
                ]),
              ),
            ),
            isTrue,
          );
        });

        test('an output chain', () {
          expect(
            rereads(
              rigState(
                outputChains: {
                  0: FxChainEnvelope(entries: [drive]),
                },
              ),
            ),
            isTrue,
          );
        });

        test('the All tracks chain', () {
          expect(
            rereads(
              rigState(allTracksChain: FxChainEnvelope(entries: [drive])),
            ),
            isTrue,
          );
        });

        test('the output buses there are', () {
          expect(rereads(rigState(outputBusCount: 2)), isTrue);
        });

        test('the input pairs', () {
          expect(
            rereads(rigState(inputSetup: InputSetup(pairs: const {0: 0}))),
            isTrue,
          );
        });

        test('the lane counts', () {
          expect(rereads(rigState(laneCounts: const {0: 2})), isTrue);
        });

        test('the inputs there are', () {
          expect(rereads(rigState(inputChannels: 4)), isTrue);
        });

        test('the excluded inputs', () {
          expect(rereads(rigState(excludedInputMask: 1)), isTrue);
        });

        test('the engine lifetime', () {
          expect(rereads(rigState(mixGeneration: 1)), isTrue);
        });

        test('but not an effect setting', () {
          final turned = drive.copyWith(params: const [0.9, 0.5, 0.5, 0.5]);
          expect(
            rereads(
              rigState(
                tracks: _tracksWith([
                  Track(effects: [turned]),
                ]),
              ),
              from: rigState(
                tracks: _tracksWith([
                  Track(effects: [drive]),
                ]),
              ),
            ),
            isFalse,
          );
        });
      });

      test('follows a rig replacement', () async {
        monitorWith([drive]);
        rigReplaced.add(null);
        await pumpEventQueue();
        expect(cubit.state.rig.chainEntriesAt(input), [drive]);
      });

      test('a reset puts one value of an External parameter where the page '
          'shows its target, and leaves the other', () {
        final parameter = ExternalParameter(
          target: const ClickVolumeTarget(),
          active: 0.1,
          inactive: 0.9,
        );
        const owned = OwnedValueSnapshots(clickVolume: 0.25);
        final now = owned.read(const ClickVolumeTarget());
        for (final active in [true, false]) {
          ExternalParameter? reset;
          cubit.resetExternalParameter(
            parameter,
            active: active,
            owned: owned,
            onReset: (next) => reset = next,
          );
          expect(reset!.active, active ? now : 0.1);
          expect(reset!.inactive, active ? 0.9 : now);
        }
      });

      test('a reset of a target that holds no value changes nothing', () {
        final parameter = ExternalParameter(
          target: const FxParamTarget(address: address, slotId: 'x', param: 0),
          active: 0.1,
          inactive: 0.9,
        );
        var called = false;
        cubit.resetExternalParameter(
          parameter,
          active: true,
          owned: const OwnedValueSnapshots(),
          onReset: (_) => called = true,
        );
        expect(called, isFalse);
      });

      test('stops listening for the rig when closed', () async {
        expect(monitorChanges.hasListener, isTrue);
        expect(rigReplaced.hasListener, isTrue);
        await cubit.close();
        expect(monitorChanges.hasListener, isFalse);
        expect(rigReplaced.hasListener, isFalse);
      });
    });

    group('removeFxAssignments', () {
      const address = FxAddress(stage: FxStage.track);
      const slot = FxSlotTarget(address: address, slotId: 'gone');
      const param = FxParamTarget(address: address, slotId: 'gone', param: 0);
      const chain = FxChainTarget(address);
      const track1 = PedalBindingKey(button: PedalButton.track1, bank: 0);
      const track2 = PedalBindingKey(button: PedalButton.track2, bank: 0);

      /// Points one assignment of every store at the effect `gone`, and one
      /// global binding at the whole chain.
      Future<void> assignEverything() async {
        await cubit.setGlobalBindings(
          PedalBindingSet([
            PedalBinding(key: track1, target: slot.canonicalString()),
            PedalBinding(key: track2, target: chain.canonicalString()),
          ]),
        );
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.copyWith(
            external: ExternalPedalSetup(
              jacks: {
                PedalCtrlJack.ctrl2: ExternalJackSetup(
                  type: ExternalJackType.expression,
                  expression: ExternalExpressionSetup(
                    mappings: [ExpressionMapping(target: param)],
                  ),
                ),
              },
            ),
          ),
        );
        final owner = Object();
        cubit.beginMidiEdit(device: 'knobs', owner: owner);
        final saved = await cubit.saveMidiMapping(
          MidiMapping(
            id: 'draft',
            source: MidiSource(
              device: 'knobs',
              kind: ControllerSourceKind.midiCc,
              number: 7,
            ),
            behavior: MidiBehavior.continuous,
            controls: [
              MidiParameterControl(
                key: param.canonicalString(),
                low: 0,
                high: 1,
              ),
            ],
          ),
          owner: owner,
          create: true,
        );
        cubit.endMidiEdit(owner);
        expect(saved.saved, isTrue);
        expect(fxAssignmentsTo(cubit.state, address, {'gone'}), 3);
      }

      void expectExternalAndMidiCleaned() {
        expect(cubit.state.midiMappings.mappings, isEmpty);
        // The jack keeps its type; only the mapping goes.
        final jack = cubit.state.pedalSetup.external.forJack(
          PedalCtrlJack.ctrl2,
        );
        expect(jack.type, ExternalJackType.expression);
        expect(jack.expression.mappings, isEmpty);
      }

      test('removes and saves every assignment to the effects, and only '
          'those', () async {
        await assignEverything();

        expect(await cubit.removeFxAssignments(address, {'gone'}), isTrue);

        expect(fxAssignmentsTo(cubit.state, address, {'gone'}), 0);
        expect(
          cubit.state.globalBindings.bindings.single.decodeTarget(),
          chain,
        );
        expectExternalAndMidiCleaned();
        // Saved, not only shown.
        expect(
          PedalBindingSet.decode((await settings.loadPedalBindings())!),
          cubit.state.globalBindings,
        );
        final midi = jsonDecode(
          (await settings.loadMidiConfiguration())!,
        ) as Map<String, dynamic>;
        expect(midi['mappings'], isEmpty);
        final setup = PedalSetup.decode((await settings.loadPedalSetup())!);
        expect(
          setup.external.forJack(PedalCtrlJack.ctrl2).expression.mappings,
          isEmpty,
        );
      });

      test('a store that fails to save is reported, and the stores after it '
          'are still cleaned and saved', () async {
        await assignEverything();
        setupStore.refuseBindings = true;

        final saved = await cubit.removeFxAssignments(address, {'gone'});

        expect(saved, isFalse);
        expectExternalAndMidiCleaned();
        final midi = jsonDecode(
          (await settings.loadMidiConfiguration())!,
        ) as Map<String, dynamic>;
        expect(midi['mappings'], isEmpty);
      });
    });

    group('mode', () {
      test('toggleMode cycles Record -> Mute -> FX -> Custom -> Record', () {
        expect(cubit.state.mode, InteractionMode.record);
        cubit.toggleMode();
        expect(cubit.state.mode, InteractionMode.mute);
        cubit.toggleMode();
        expect(cubit.state.mode, InteractionMode.fx);
        cubit.toggleMode();
        expect(cubit.state.mode, InteractionMode.custom);
        cubit.toggleMode();
        expect(cubit.state.mode, InteractionMode.record);
      });

      for (final home in [InteractionMode.record, InteractionMode.mute]) {
        for (final mode in InteractionMode.values) {
          if (mode == InteractionMode.record || mode == InteractionMode.mute) {
            continue;
          }
          test('MODE leaves ${mode.name} for ${home.name}, the mode the '
              'player came from (SEG-148)', () async {
            when(() => looper.setTunerInput(input: any(named: 'input')))
                .thenReturn(EngineResult.ok);
            cubit
              ..setMode(home)
              ..setMode(mode);
            transport.press(PedalButton.mode, down: true);
            await pumpEventQueue();
            transport.press(PedalButton.mode, down: false);
            await pumpEventQueue();
            expect(cubit.state.mode, home);
          });
        }
      }

      for (final from in [
        InteractionMode.mute,
        InteractionMode.fx,
        InteractionMode.custom,
        InteractionMode.peel,
        InteractionMode.sessions,
      ]) {
        test('a new session started from ${from.name}, entered from Mute, '
            'lands in Record; an opened one stays (SEG-148)', () {
          cubit
            ..setMode(InteractionMode.mute)
            ..setMode(from);
          sessions.sessionLoaded();
          expect(cubit.state.mode, from);
          sessions.newSessionStarted();
          expect(cubit.state.mode, InteractionMode.record);
          // Mute is not remembered past it.
          cubit
            ..setMode(InteractionMode.fade)
            ..exitMode();
          expect(cubit.state.mode, InteractionMode.record);
        });
      }

      test('Exit on a Custom pedal leaves as MODE does', () async {
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.withCustom(
            PedalButton.clear,
            bank: 0,
            pair: const ControlGesturePair(
              press: ModeAction(InteractionMode.record),
            ),
          ),
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..setMode(InteractionMode.custom)
          ..activateFootCustomPedal(PedalButton.clear);
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('Mute is remembered through more than one mode', () async {
        cubit
          ..setMode(InteractionMode.mute)
          ..setMode(InteractionMode.custom)
          ..setMode(InteractionMode.fade)
          ..exitMode();
        expect(cubit.state.mode, InteractionMode.custom);
        cubit.exitMode();
        expect(cubit.state.mode, InteractionMode.mute);
        cubit.exitMode();
        expect(cubit.state.mode, InteractionMode.record);
        cubit
          ..setMode(InteractionMode.fade)
          ..exitMode();
        expect(cubit.state.mode, InteractionMode.record);
      });

      // Every mode, so a new one cannot be forgotten (SEG-292). Mute is one of
      // the two basic states, not a foot mode.
      for (final mode in InteractionMode.values) {
        if (mode.isPlateState || mode == InteractionMode.custom) continue;

        test('${mode.name} opened from Custom leaves for the Custom bank it '
            'was opened from, by foot and by touch, and Custom for Mute '
            '(SEG-292)', () async {
          when(() => looper.setTunerInput(input: any(named: 'input')))
              .thenReturn(EngineResult.ok);
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.withCustom(
              PedalButton.clear,
              bank: 1,
              pair: ControlGesturePair(press: ModeAction(mode)),
            ),
          );
          cubit
            ..setMode(InteractionMode.mute)
            ..setMode(InteractionMode.custom)
            ..toggleBank();

          transport.press(PedalButton.clear, down: true);
          await pumpEventQueue();
          transport.press(PedalButton.clear, down: false);
          await pumpEventQueue();
          expect(cubit.state.mode, mode);
          transport.press(PedalButton.mode, down: true);
          await pumpEventQueue();
          transport.press(PedalButton.mode, down: false);
          await pumpEventQueue();
          expect(cubit.state.mode, InteractionMode.custom);
          expect(cubit.state.activeBank, 1);

          cubit.activateFootCustomPedal(PedalButton.clear);
          expect(cubit.state.mode, mode);
          cubit.exitMode();
          expect(cubit.state.mode, InteractionMode.custom);
          expect(cubit.state.activeBank, 1);

          cubit.exitMode();
          expect(cubit.state.mode, InteractionMode.mute);
        });

        test('${mode.name} opened from a mode that Custom opened still finds '
            'its way back to Custom (SEG-292)', () {
          when(() => looper.setTunerInput(input: any(named: 'input')))
              .thenReturn(EngineResult.ok);
          final between = mode == InteractionMode.mixer
              ? InteractionMode.fade
              : InteractionMode.mixer;
          cubit
            ..setMode(InteractionMode.custom)
            ..setMode(between)
            ..setMode(mode)
            ..exitMode();
          // FX goes back one mode at a time.
          if (mode == InteractionMode.fx) {
            expect(cubit.state.mode, between);
            cubit.exitMode();
          }
          expect(cubit.state.mode, InteractionMode.custom);
          cubit.exitMode();
          expect(cubit.state.mode, InteractionMode.record);
          // Custom is not remembered past it.
          cubit
            ..setMode(mode)
            ..exitMode();
          expect(cubit.state.mode, InteractionMode.record);
        });
      }

      test('a new pedal setup keeps the way back from FX to Custom '
          '(SEG-292)', () async {
        await cubit.load();
        cubit
          ..setMode(InteractionMode.custom)
          ..setMode(InteractionMode.fx);
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.copyWith(modeHold: InteractionMode.mixer),
        );
        cubit.exitMode();
        expect(cubit.state.mode, InteractionMode.custom);
      });

      test("back from another mode, a stopped rig keeps the player's Mute "
          'choice', () {
        const stopped = [
          Track(state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
        ];
        setEngine(_tracksWith(stopped));
        cubit
          ..setMode(InteractionMode.mute)
          ..trackPressed(1);
        expect(cubit.state.parkedResume, {0});
        cubit
          ..setMode(InteractionMode.fade)
          ..exitMode();
        expect(cubit.state.mode, InteractionMode.mute);
        expect(cubit.state.parkedResume, {0});
        // Record starts over.
        cubit
          ..setMode(InteractionMode.record)
          ..setMode(InteractionMode.mute);
        expect(cubit.state.parkedResume, {0, 1});
      });

      test('a Mute left while the loops ran comes back with every track', () {
        const loop = Track(state: TrackState.playing, lengthFrames: 48000);
        setEngine(_tracksWith(const [loop]));
        cubit
          ..setMode(InteractionMode.mute)
          ..setMode(InteractionMode.custom);
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit.exitMode();
        expect(cubit.state.parkedResume, {0, 1});
      });

      test('entering Mute previews the whole content set as parkedResume', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 2,
              state: TrackState.stopped,
              muted: true,
              lengthFrames: 48000,
            ),
          ]),
        );
        cubit.toggleMode();
        // Stopped and muted content is included — Rec/Play resumes it all.
        expect(cubit.state.parkedResume, {0, 2});
      });

      test('entering Mute leaves a live capture recording (the mode toggle '
          'is a view change, not a transport action)', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        cubit.toggleMode();
        // No finalize: the take keeps recording until the user ends it
        // explicitly (back in Rec mode, Rec/Play — or Stop).
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        verifyNever(() => looper.record());
        expect(cubit.state.mode, InteractionMode.mute);
        // The capture still previews as a parked-resume member.
        expect(cubit.state.parkedResume, {0});
      });

      test('setMode to the current mode is a no-op', () {
        cubit.setMode(InteractionMode.record);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        expect(cubit.state.mode, InteractionMode.record);
      });

      test('a stored Mute default boots Record and is marked once', () async {
        await setupStore.setString('looper.default_mode', 'mute');
        cubit.setMode(InteractionMode.mute);
        await cubit.load();
        expect(cubit.state.mode, InteractionMode.record);
        expect(cubit.state.retiredBootMode, InteractionMode.mute);
        // Read once: the key is gone, so the next start has nothing to say.
        expect(await settings.takeRetiredDefaultInteractionMode(), isNull);
      });

      for (final token in ['record', 'play', 'fx', 'custom']) {
        test('a stored "$token" default boots Record with no notice', () async {
          await setupStore.setString('looper.default_mode', token);
          await cubit.load();
          expect(cubit.state.mode, InteractionMode.record);
          expect(cubit.state.retiredBootMode, isNull);
          expect(await settings.takeRetiredDefaultInteractionMode(), isNull);
        });
      }

      // An install that was set up before this build: a stored pedal setup,
      // bindings or boot default.
      final upgrades = <String, Future<void> Function()>{
        'pedal setup': () =>
            settings.savePedalSetup(const PedalSetup().encode()),
        'bindings': () =>
            settings.savePedalBindings(PedalBindingSet(const []).encode()),
        'boot default': () =>
            setupStore.setString('looper.default_mode', 'record'),
      };
      for (final MapEntry(key: what, value: store) in upgrades.entries) {
        test(
          'the first FX entry after an upgrade with a stored $what says '
          'once that Stop no longer sweeps the track chains (#1229)',
          () async {
            await store();
            await cubit.load();
            expect(cubit.state.fxStopChangeNotice, isFalse);
            cubit.setMode(InteractionMode.fx);
            expect(cubit.state.fxStopChangeNotice, isTrue);
            await pumpEventQueue();
            expect(await settings.loadFxStopChangeNoticeShown(), isTrue);
          },
        );
      }

      // A fresh install is never told. Boot stores that with the default
      // pedal setup, which would otherwise make the next boot read this
      // install as an upgrade (#1229 review L1, #1908).
      test('a fresh install never hears about the old Stop, and boot stores '
          'that with the default setup', () async {
        await cubit.load();
        await pumpEventQueue();
        expect(await settings.loadFxStopChangeNoticeShown(), isTrue);
        expect(await settings.loadPedalSetup(), PedalSetup.fresh.encode());
        cubit.setMode(InteractionMode.fx);
        expect(cubit.state.fxStopChangeNotice, isFalse);
      });

      test('an install already told hears nothing on FX entry', () async {
        await settings.saveFxStopChangeNoticeShown();
        await cubit.load();
        cubit.setMode(InteractionMode.fx);
        expect(cubit.state.fxStopChangeNotice, isFalse);
      });

      test('no stored default boots Record with no notice', () async {
        await cubit.load();
        expect(cubit.state.mode, InteractionMode.record);
        expect(cubit.state.retiredBootMode, isNull);
      });

      test('entering FX mode FINALIZES a live capture at the entry gesture '
          'via the immediate-finalize primitive, never a record press '
          '(#405)', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        cubit.setMode(InteractionMode.fx);
        // The primitive, not record(): a record press under quantize ARMS a
        // loop-top finalize instead of ending the take — the withdrawn A5
        // attempt this entry replaces. finalizeTake ends the take on-grid
        // (rounded up, tail silent) with no arm machinery involved.
        verify(() => looper.finalizeTake(channel: 0)).called(1);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        verifyNever(() => looper.record());
        expect(cubit.state.mode, InteractionMode.fx);
      });

      test('a DEFINING take survives FX entry: the engine refusal is the '
          'fallback, silently accepted (#405)', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        // The engine refuses the defining take (finalizing it would let a
        // mode switch set the session's bar length). The cubit asks — it
        // cannot know which take defines the grid — and accepts the refusal
        // as "the capture survives", entering FX regardless.
        when(() => looper.finalizeTake(channel: any(named: 'channel')))
            .thenReturn(EngineResult.invalid);
        cubit.setMode(InteractionMode.fx);
        verify(() => looper.finalizeTake(channel: 0)).called(1);
        expect(cubit.state.mode, InteractionMode.fx);
      });

      test('entering FX mode leaves a live OVERDUB running — punch-out is '
          'out of scope, exactly as under Mute (#405 decision 2)', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
          ]),
        );
        cubit.setMode(InteractionMode.fx);
        verifyNever(() => looper.finalizeTake(channel: any(named: 'channel')));
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        expect(cubit.state.mode, InteractionMode.fx);
      });

      test('entering FX mode mid COUNT-IN aborts it — nothing has been '
          'captured, and no track even reads as recording yet (#405 '
          'decision 3)', () {
        // Empty-looking tracks can already have queued launch requests.
        // Cancel each address; finalizeTake must not impersonate global Stop.
        final state = _stateWith(_emptyTracks(), countingIn: true);
        when(() => looper.state).thenReturn(state);
        looperStates.add(state);

        cubit.setMode(InteractionMode.fx);

        for (var channel = 0; channel < 8; channel++) {
          verify(() => looper.cancelArm(channel: channel)).called(1);
        }
        verifyNever(() => looper.finalizeTake(channel: any(named: 'channel')));
        expect(cubit.state.mode, InteractionMode.fx);
      });

      test(
        'FX entry cancels earlier requests before membership publication',
        () {
          setEngine(_emptyTracks());

          cubit.setMode(InteractionMode.fx);

          for (var channel = 0; channel < 8; channel++) {
            verify(() => looper.cancelArm(channel: channel)).called(1);
          }
          verifyNever(() => looper.record(channel: any(named: 'channel')));
          verifyNever(
            () => looper.finalizeTake(channel: any(named: 'channel')),
          );
          verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        },
      );

      test(
        'FX entry stays on transport controls when cancellation is refused',
        () {
          when(() => looper.cancelArm(channel: 6))
              .thenReturn(EngineResult.invalid);
          cubit.setMode(InteractionMode.fx);
          expect(cubit.state.mode, InteractionMode.record);
          verifyNever(
            () => looper.finalizeTake(channel: any(named: 'channel')),
          );
          when(() => looper.cancelArm(channel: 6)).thenReturn(EngineResult.ok);
          cubit.setMode(InteractionMode.fx);
          expect(cubit.state.mode, InteractionMode.fx);
        },
      );

      test('the arm sweep runs BEFORE the finalize on a capturing track with '
          'a pending loop-top finalize arm — the primitive refuses under a '
          'live arm, and the sweep is what retires it (#405)', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.recording, pending: true),
          ]),
        );
        cubit.setMode(InteractionMode.fx);
        verifyInOrder([
          () => looper.cancelArm(channel: 0),
          () => looper.finalizeTake(channel: 0),
        ]);
      });

      test(
        'entering FX mode CANCELS a pending arm rather than recording it',
        () {
          setEngine(_tracksWith(const [Track(pending: true)]));
          // The arm has not fired, so nothing is "capturing" — but leaving it
          // would start a take seconds later with every FX-mode control inert.
          cubit.setMode(InteractionMode.fx);

          // The distinction is the whole point: `record()` is only a cancel
          // for an arm whose trigger it owns, and only while the conditions
          // that created the arm still hold — with the transport parked the
          // same call STARTS the capture (pinned natively by
          // test_record_press_on_pending_arm_starts_when_parked). Asserting
          // "a record command was issued" cannot tell those apart, so pin the
          // unconditional cancel instead.
          verify(() => looper.cancelArm(channel: 0)).called(1);
          verifyNever(() => looper.record(channel: any(named: 'channel')));
          verifyNever(() => looper.record());
        },
      );

      test('an armed PUNCH-OUT on a capturing track has its arm cancelled and '
          'the take left alone', () {
        // pending AND capturing at once: a quantized punch-out waiting for the
        // loop top. Only the arm is retired — re-pressing record here would
        // have re-armed the very thing just cancelled.
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, pending: true),
          ]),
        );
        cubit.setMode(InteractionMode.fx);

        verify(() => looper.cancelArm(channel: 0)).called(1);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        verifyNever(() => looper.record());
        // And the dub itself is untouched: overdubbing is not RECORDING, so
        // the immediate finalize never fires for it (#405 decision 2).
        verifyNever(() => looper.finalizeTake(channel: any(named: 'channel')));
      });

      test(
        'FX cancellation stays safe with an already retired published arm',
        () {
          // The polled snapshot still shows an arm the engine has already
          // retired; the live read is what the sweep must follow.
          looperStates.add(
            _stateWith(_tracksWith(const [Track(pending: true)])),
          );
          when(() => looper.state).thenReturn(
            _stateWith(
              _tracksWith(const [
                Track(state: TrackState.playing, lengthFrames: 48000),
              ]),
            ),
          );

          cubit.setMode(InteractionMode.fx);

          for (var channel = 0; channel < 8; channel++) {
            verify(() => looper.cancelArm(channel: channel)).called(1);
          }
          verifyNever(() => looper.record(channel: any(named: 'channel')));
          verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        },
      );

      test('entering FX mode with nothing capturing touches the transport '
          'not at all', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit.setMode(InteractionMode.fx);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        verifyNever(() => looper.record());
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        verifyNever(() => looper.finalizeTake(channel: any(named: 'channel')));
      });

      test('side effects fire for the LANDED mode only — the cycle never '
          'runs an intermediate mode entry (A5)', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        // Watch the EMITTED states, not just the final one: an implementation
        // that walked the cycle (setMode(mute) then setMode(fx)) would land
        // the same way while firing mute's entry on the way through, and a
        // final-state assertion could never see it — fx's own entry clears
        // exactly what mute's would have latched.
        final seen = <(InteractionMode, Set<int>)>[];
        final sub = cubit.stream.listen(
          (s) => seen.add((s.mode, s.parkedResume)),
        );
        addTearDown(() => unawaited(sub.cancel()));

        cubit
          ..toggleMode() // -> mute, which DOES latch (it is the landed mode)
          ..toggleMode(); // -> fx
        await pumpEventQueue();

        expect(seen.map((e) => e.$1), [
          InteractionMode.mute,
          InteractionMode.fx,
        ], reason: 'each tap lands exactly one mode');
        expect(seen.first.$2, {0}, reason: 'mute landed, so mute latched');
        expect(seen.last.$2, isEmpty, reason: 'fx landed, so fx cleared');

        // ...and jumping straight to FX skips mute's entry entirely: no
        // intermediate state is emitted at all.
        seen.clear();
        cubit
          ..setMode(InteractionMode.record)
          ..setMode(InteractionMode.fx);
        await pumpEventQueue();
        expect(seen.map((e) => e.$1), [
          InteractionMode.record,
          InteractionMode.fx,
        ]);
      });

      test('FX entry clears the stored mute-mode intent', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit.toggleMode(); // -> mute, parkedResume = {0}
        expect(cubit.state.parkedResume, {0});
        cubit.toggleMode(); // -> fx
        expect(cubit.state.parkedResume, isEmpty);
        expect(cubit.state.excluded, isEmpty);
      });
    });

    group('Pedal setup Press and Hold', () {
      Future<void> stomp(PedalButton button) async {
        transport
          ..press(button, down: true)
          ..press(button, down: false);
        await pumpEventQueue();
      }

      // A Clear track Hold fires at 1150 ms: its 350 ms pause plus the
      // 800 ms threshold (#1652). Every other Hold fires at 800 ms.
      Future<void> hold(PedalButton button, {int ms = 850}) async {
        transport.press(button, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(Duration(milliseconds: ms));
        transport.press(button, down: false);
        await pumpEventQueue();
      }

      test('fresh setup keeps Mute Press and Custom Hold', () {
        expect(cubit.state.pedalSetup.modePress, InteractionMode.mute);
        expect(cubit.state.pedalSetup.modeHold, InteractionMode.custom);
      });

      test('Press waits for release when MODE has a Hold', () async {
        transport.press(PedalButton.mode, down: true);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.record);
        transport.press(PedalButton.mode, down: false);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('MODE without Hold acts on contact', () async {
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.copyWith(clearModeHold: true),
        );
        transport.press(PedalButton.mode, down: true);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test(
        'MODE Hold fires at threshold, with no second Press on release',
        () async {
          transport.press(PedalButton.mode, down: true);
          await pumpEventQueue();
          expect(cubit.state.mode, InteractionMode.record);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          expect(cubit.state.mode, InteractionMode.custom);
          expect(transport.lastFrame?.mode, PedalMode.custom);
          transport.press(PedalButton.mode, down: false);
          await pumpEventQueue();
          expect(cubit.state.mode, InteractionMode.custom);
          expect(performance.armedDirectory, isNull);
        },
      );

      test('Custom MODE exits to the Mute it was entered from', () async {
        await stomp(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.mute);
        await hold(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.custom);
        await stomp(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('an explicitly saved FX Hold keeps its return door', () async {
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.copyWith(modeHold: InteractionMode.fx),
        );
        await stomp(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.mute);
        await hold(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.fx);
        await hold(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('BANK tap pages on release while Hold remains the physical '
          'performance-recording path', () async {
        transport.press(PedalButton.bank, down: true);
        await pumpEventQueue();
        expect(cubit.state.activeBank, 0);
        transport.press(PedalButton.bank, down: false);
        await pumpEventQueue();
        expect(cubit.state.activeBank, 1);
        expect(performance.armedDirectory, isNull);
        wireRecorder();

        final armed = awaitStatus(performance, PerformanceCaptureStatus.armed);
        await hold(PedalButton.bank);
        await armed;
        expect(cubit.state.activeBank, 1, reason: 'Hold retires the page tap');
        expect(performance.armedDirectory, isNotNull);
      });

      test(
        'Record/Play remains immediate and its Hold undoes the take',
        () async {
          transport.press(PedalButton.recPlay, down: true);
          await pumpEventQueue();
          verify(() => looper.record()).called(1);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          verify(() => looper.undo()).called(1);
          transport.press(PedalButton.recPlay, down: false);
          await pumpEventQueue();
        },
      );

      test('a Record Hold that began by bringing a muted running track back '
          'leaves its audio alone (SEG-141)', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, muted: true, lengthFrames: 48000),
          ]),
        );
        await pumpEventQueue();
        transport.press(PedalButton.recPlay, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        transport.press(PedalButton.recPlay, down: false);
        await pumpEventQueue();
        verifyNever(() => looper.record());
        verifyNever(() => looper.undo(channel: any(named: 'channel')));
        verifyNever(() => looper.undo());
      });

      test('Record Hold follows the new selection before it fires', () async {
        transport.press(PedalButton.recPlay, down: true);
        await pumpEventQueue();
        cubit.selectTrack(2);
        await Future<void>.delayed(const Duration(milliseconds: 850));
        verify(() => looper.undo(channel: 2)).called(1);
        verifyNever(() => looper.undo());
        transport.press(PedalButton.recPlay, down: false);
        await pumpEventQueue();
      });

      test('Record Hold remains available in Mute mode', () async {
        cubit.setMode(InteractionMode.mute);
        transport.press(PedalButton.recPlay, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        verify(() => looper.undo()).called(1);
        transport.press(PedalButton.recPlay, down: false);
        await pumpEventQueue();
      });

      test('a Track Hold can clear its contact-selected track', () async {
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.copyWith(trackHold: TrackHold.clearTrack),
        );
        await hold(PedalButton.track3, ms: 1200);
        expect(cubit.state.cursor, 2);
        verify(() => looper.clear(channel: 2)).called(1);
      });

      test(
        'Track Hold follows the current bank position until it fires',
        () async {
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.copyWith(trackHold: TrackHold.clearTrack),
          );
          transport.press(PedalButton.track1, down: true);
          await pumpEventQueue();
          cubit.browseBank(1);
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          verify(() => looper.clear(channel: 4)).called(1);
          verifyNever(() => looper.clear());
          transport.press(PedalButton.track1, down: false);
          await pumpEventQueue();
        },
      );

      test(
        'Arm overdub Hold does not start a take on an empty track',
        () async {
          await hold(PedalButton.track2);
          verifyNever(() => looper.record(channel: 1, resume: false));
        },
      );

      test(
        'Arm overdub Hold starts only when the track has loop content',
        () async {
          setEngine(
            _tracksWith(const [
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          verifyNever(() => looper.record(channel: 1, resume: false));
          await Future<void>.delayed(const Duration(milliseconds: 850));
          verify(() => looper.record(channel: 1, resume: false)).called(1);
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        },
      );

      test(
        'Arm overdub Hold leaves a take started during the hold recording',
        () async {
          setEngine(
            _tracksWith(const [
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          // The native callback can begin an overdub before the repository's
          // next UI poll. Only the fresh repository pull sees it yet.
          when(() => looper.state).thenReturn(
            _stateWith(
              _tracksWith(const [
                Track(
                  channel: 1,
                  state: TrackState.recording,
                  lengthFrames: 48000,
                ),
              ]),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 850));
          verifyNever(() => looper.record(channel: 1, resume: false));
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        },
      );

      test(
        'Arm overdub Hold leaves an existing quantized arm pending',
        () async {
          setEngine(
            _tracksWith(const [
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          when(() => looper.state).thenReturn(
            _stateWith(
              _tracksWith(const [
                Track(
                  channel: 1,
                  state: TrackState.playing,
                  lengthFrames: 48000,
                  pending: true,
                ),
              ]),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 850));
          verifyNever(() => looper.record(channel: 1, resume: false));
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        },
      );

      group('Clear track Hold fills its pill (#1534, #1652)', () {
        List<ClearHoldMessage> fills() =>
            transport.sent.whereType<ClearHoldMessage>().toList();

        setUp(() async {
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.copyWith(trackHold: TrackHold.clearTrack),
          );
          transport.sent.clear();
        });

        test(
          'nothing shows in the first 350 ms, and a release then is a press',
          () async {
            setEngine(
              _tracksWith(const [
                Track(
                  channel: 2,
                  state: TrackState.playing,
                  lengthFrames: 48000,
                ),
              ]),
            );
            transport.press(PedalButton.track3, down: true);
            await pumpEventQueue();
            expect(cubit.state.cursor, 2);
            expect(transport.lastFrame!.colorFor(PedalButton.track3), ledWhite);
            await Future<void>.delayed(const Duration(milliseconds: 200));
            expect(fills(), isEmpty);
            expect(transport.lastFrame!.colorFor(PedalButton.track3), ledWhite);
            transport.press(PedalButton.track3, down: false);
            await pumpEventQueue();
            expect(transport.lastFrame!.colorFor(PedalButton.track3), ledRed);
            await Future<void>.delayed(const Duration(milliseconds: 1000));
            expect(fills(), isEmpty);
            verifyNever(() => looper.clear(channel: any(named: 'channel')));
          },
        );

        test('after the pause it fills from 0 until the clear fires', () async {
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 200));
          expect(fills(), isEmpty);
          await Future<void>.delayed(const Duration(milliseconds: 550));
          // 750 ms held: the fill started at 350 and has run about 400 of
          // its 800 ms (later on a loaded machine).
          final running = fills();
          expect(
            running.first,
            const ClearHoldMessage(button: PedalButton.track3),
          );
          expect(running.length, greaterThan(2));
          expect(running.every((m) => m.button == PedalButton.track3), isTrue);
          final progress = [for (final m in running) m.progress];
          for (var i = 1; i < progress.length; i++) {
            expect(progress[i], greaterThanOrEqualTo(progress[i - 1]));
          }
          expect(progress.last, inInclusiveRange(64, 200));
          verifyNever(() => looper.clear(channel: any(named: 'channel')));

          await Future<void>.delayed(const Duration(milliseconds: 500));
          verify(() => looper.clear(channel: 2)).called(1);
          // The ends meet when it fires: 255 once, straight from the last
          // step with no empty message between, then the end of the fill.
          // The board's flash confirms the clear on its own clock.
          const met = ClearHoldMessage(
            button: PedalButton.track3,
            progress: 255,
          );
          final atFire = fills();
          final first = atFire.indexOf(met);
          expect(first, greaterThan(0));
          expect(atFire.where((m) => m == met), hasLength(1));
          expect(atFire[first - 1].button, PedalButton.track3);
          expect(atFire[first - 1].progress, lessThan(255));
          expect(atFire[first + 1], const ClearHoldMessage());
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(fills().last, const ClearHoldMessage());
          final settled = fills().length;
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(fills(), hasLength(settled));
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          expect(fills(), hasLength(settled));
        });

        test('the clear fires at 1150 ms, not 800', () async {
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 900));
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
          expect(fills().where((m) => m.progress == 255), isEmpty);
          await Future<void>.delayed(const Duration(milliseconds: 350));
          verify(() => looper.clear(channel: 2)).called(1);
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
        });

        test('other Holds keep the 800 ms threshold', () async {
          // Undo's Hold redoes at 800 ms while Track Hold clears.
          await hold(PedalButton.undo);
          verify(() => looper.redo()).called(1);
          verifyNever(() => looper.undo(channel: any(named: 'channel')));
          // A Custom Clear all Hold fills from the press and fires at 800 ms.
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.withCustom(
              PedalButton.track1,
              bank: 0,
              pair: const ControlGesturePair(
                hold: CommandAction(ControlCommand.clearAll),
              ),
            ),
          );
          cubit.setMode(InteractionMode.custom);
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          transport.sent.clear();
          transport.press(PedalButton.track1, down: true);
          await pumpEventQueue();
          expect(
            fills().first,
            const ClearHoldMessage(button: PedalButton.track1),
          );
          await Future<void>.delayed(const Duration(milliseconds: 850));
          await pumpEventQueue();
          verify(() => looper.clearAll([0])).called(1);
          transport.press(PedalButton.track1, down: false);
          await pumpEventQueue();
        });

        test('a release after the pause, before it fires, ends it and clears '
            'nothing', () async {
          transport.press(PedalButton.track1, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 600));
          expect(fills().last.button, PedalButton.track1);
          transport.press(PedalButton.track1, down: false);
          await pumpEventQueue();
          expect(fills().last, const ClearHoldMessage());
          final settled = fills().length;
          await Future<void>.delayed(const Duration(milliseconds: 700));
          expect(fills(), hasLength(settled));
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
        });

        test('a mode change ends it', () async {
          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 450));
          expect(fills().last.button, PedalButton.track2);
          cubit.setMode(InteractionMode.mute);
          await pumpEventQueue();
          expect(fills().last, const ClearHoldMessage());
          final settled = fills().length;
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(fills(), hasLength(settled));
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        });

        test('a mode change in the pause sends nothing', () async {
          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          cubit.setMode(InteractionMode.mute);
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          expect(fills(), isEmpty);
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        });

        test(
          'the pill shows its own state under the fill, not pressed',
          () async {
            setEngine(
              _tracksWith(const [
                Track(
                  channel: 2,
                  state: TrackState.playing,
                  lengthFrames: 48000,
                ),
              ]),
            );
            transport.press(PedalButton.track3, down: true);
            await pumpEventQueue();
            await Future<void>.delayed(const Duration(milliseconds: 450));
            expect(transport.lastFrame!.colorFor(PedalButton.track3), ledRed);
            // Released early: the fill ends and the pill reads as before.
            transport.press(PedalButton.track3, down: false);
            await pumpEventQueue();
            expect(transport.lastFrame!.colorFor(PedalButton.track3), ledRed);
            expect(fills().last, const ClearHoldMessage());
          },
        );

        test('a bank change mid-hold moves the clearing bar to the track '
            'that clears (SEG-229)', () async {
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 450));
          expect(cubit.state.trackClearHold.channel, 2);
          cubit.browseBank(1);
          await pumpEventQueue();
          // The hold follows the bank position; the bar names that track.
          expect(cubit.state.trackClearHold.channel, 6);
          await Future<void>.delayed(const Duration(milliseconds: 800));
          verify(() => looper.clear(channel: 6)).called(1);
          verifyNever(() => looper.clear(channel: 2));
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
        });

        test('the stage names the held track and how far the hold has run '
            '(SEG-229)', () async {
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 450));
          final hold = cubit.state.trackClearHold;
          expect(hold.channel, 2);
          expect(hold.elapsed, greaterThan(Duration.zero));
          expect(hold.elapsed, lessThan(hold.fillTime));
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          expect(cubit.state.trackClearHold, TrackClearHold.none);
        });

        test('a hold that is not a clear keeps the pressed colour', () async {
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.copyWith(trackHold: TrackHold.armOverdub),
          );
          setEngine(
            _tracksWith(const [
              Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame!.colorFor(PedalButton.track3), ledWhite);
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
        });

        test('a refused clear fills but sends no confirmation', () async {
          when(() => looper.clear(channel: any(named: 'channel')))
              .thenReturn(EngineResult.notReady);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          verify(() => looper.clear(channel: 2)).called(1);
          expect(fills(), isNotEmpty);
          expect(fills().where((m) => m.progress == 255), isEmpty);
          expect(fills().last, const ClearHoldMessage());
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
        });

        test('a hold that can no longer fire stops filling', () async {
          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 450));
          takeIsLocked = true;
          await Future<void>.delayed(const Duration(milliseconds: 60));
          expect(fills().last, const ClearHoldMessage());
          final settled = fills().length;
          await Future<void>.delayed(const Duration(milliseconds: 750));
          expect(fills(), hasLength(settled));
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
          takeIsLocked = false;
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        });

        test(
          'a hold that can no longer fire in the pause never fills',
          () async {
            transport.press(PedalButton.track2, down: true);
            await pumpEventQueue();
            await Future<void>.delayed(const Duration(milliseconds: 100));
            takeIsLocked = true;
            await Future<void>.delayed(const Duration(milliseconds: 1100));
            expect(fills(), isEmpty);
            verifyNever(() => looper.clear(channel: any(named: 'channel')));
            takeIsLocked = false;
            transport.press(PedalButton.track2, down: false);
            await pumpEventQueue();
          },
        );

        test(
          'an older pending hold fills again when a newer one settles',
          () async {
            transport.press(PedalButton.track1, down: true);
            await pumpEventQueue();
            await Future<void>.delayed(const Duration(milliseconds: 450));
            transport.press(PedalButton.track2, down: true);
            await pumpEventQueue();
            // Track 2 is still in its pause: track 1 keeps filling.
            expect(fills().last.button, PedalButton.track1);
            await Future<void>.delayed(const Duration(milliseconds: 400));
            expect(fills().last.button, PedalButton.track2);
            transport.press(PedalButton.track2, down: false);
            await pumpEventQueue();
            final resumed = fills().last;
            expect(resumed.button, PedalButton.track1);
            // Track 1's own clock: about 500 of its 800 ms.
            expect(resumed.progress, greaterThanOrEqualTo(120));
            await Future<void>.delayed(const Duration(milliseconds: 400));
            verify(() => looper.clear()).called(1);
            transport.press(PedalButton.track1, down: false);
            await pumpEventQueue();
          },
        );

        test('Arm overdub Hold fills nothing', () async {
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.copyWith(trackHold: TrackHold.armOverdub),
          );
          await hold(PedalButton.track2);
          expect(fills(), isEmpty);
        });
      });

      group('Track Hold in Mute mode (#1671)', () {
        List<ClearHoldMessage> fills() =>
            transport.sent.whereType<ClearHoldMessage>().toList();

        /// Each clear the engine took, with whether anything had muted or
        /// stopped a track before it: what an Undo of it brings back.
        late List<({int channel, bool mutedBefore, bool stoppedBefore})> clears;
        late bool anyMute;
        late bool anyStop;

        setUp(() {
          clears = [];
          anyMute = false;
          anyStop = false;
          when(() => looper.clear(channel: any(named: 'channel')))
              .thenAnswer((call) {
                clears.add((
                  channel: call.namedArguments[#channel] as int,
                  mutedBefore: anyMute,
                  stoppedBefore: anyStop,
                ));
                return EngineResult.ok;
              });
          when(
            () => looper.setMute(
              muted: any(named: 'muted'),
              channel: any(named: 'channel'),
              byStop: any(named: 'byStop'),
            ),
          ).thenAnswer((_) {
            anyMute = true;
            return EngineResult.ok;
          });
          when(() => looper.stopTrack(channel: any(named: 'channel')))
              .thenAnswer((_) {
                anyStop = true;
                return EngineResult.ok;
              });
          // Track 3 (channel 2) is the only one playing: the last audible.
          setEngine(
            _tracksWith(const [
              Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
        });

        // A setup Save first waits on load(), which enters Record, so Mute
        // is set after it.
        Future<void> setUpHold(TrackHold hold) async {
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.copyWith(trackHold: hold),
          );
          cubit.setMode(InteractionMode.mute);
          transport.sent.clear();
        }

        /// Waits for [done] on the wall clock, so an assertion after a timer
        /// never races a loaded machine; fails after three seconds.
        Future<void> until(bool Function() done) async {
          final waited = Stopwatch()..start();
          while (!done()) {
            if (waited.elapsed > const Duration(seconds: 3)) {
              fail('timed out waiting for the hold');
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }

        test('with Clear track, a short press mutes on release', () async {
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(anyMute, isFalse);
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          verify(() => looper.setMute(muted: true, channel: 2)).called(1);
          expect(clears, isEmpty);
          expect(fills(), isEmpty);
        });

        test('a hold clears after the pause and the fill, and never '
            'toggles the mute', () async {
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          // Well inside the 350 ms pause.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(fills(), isEmpty);
          await until(() => fills().isNotEmpty);
          expect(
            fills().first,
            const ClearHoldMessage(button: PedalButton.track3),
          );
          expect(clears, isEmpty);
          await until(() => clears.isNotEmpty);
          expect(clears.map((c) => c.channel), [2]);
          expect(
            fills(),
            contains(
              const ClearHoldMessage(button: PedalButton.track3, progress: 255),
            ),
          );
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          // The release after a clear is silent.
          expect(anyMute, isFalse);
          verifyNever(
            () => looper.setMute(
              muted: any(named: 'muted'),
              channel: any(named: 'channel'),
              byStop: any(named: 'byStop'),
            ),
          );
        });

        test('Undo of the clear brings the track back un-muted and playing, '
            'as it was', () async {
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await until(() => clears.isNotEmpty);
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          // The engine files the restore point at the clear: nothing had
          // muted or stopped the track by then.
          expect(clears.single, (
            channel: 2,
            mutedBefore: false,
            stoppedBefore: false,
          ));
          await stomp(PedalButton.undo);
          verify(() => looper.undo(channel: any(named: 'channel'))).called(1);
          expect(anyMute, isFalse);
        });

        test('the last audible track held to clear does not park the loop '
            'first', () async {
          await setUpHold(TrackHold.clearTrack);
          final resume = cubit.state.parkedResume;
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await until(() => clears.isNotEmpty);
          expect(clears.single.stoppedBefore, isFalse);
          expect(cubit.state.parkedResume, resume);
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          expect(anyStop, isFalse);
        });

        test('Clear track follows the bank position until it fires', () async {
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track1, down: true);
          await pumpEventQueue();
          cubit.browseBank(1);
          await until(() => clears.isNotEmpty);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(clears.map((c) => c.channel), [4]);
          transport.press(PedalButton.track1, down: false);
          await pumpEventQueue();
        });

        test('a short press mutes the track pressed, whatever the bank is at '
            'release', () async {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
              Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track1, down: true);
          await pumpEventQueue();
          cubit.browseBank(1);
          transport.press(PedalButton.track1, down: false);
          await pumpEventQueue();
          verify(() => looper.setMute(muted: true)).called(1);
          verifyNever(() => looper.setMute(muted: true, channel: 4));
        });

        test(
          'Loop: a track that is overdubbing is cleared, as in Record',
          () async {
            setEngine(
              _tracksWith(const [
                Track(
                  channel: 2,
                  state: TrackState.overdubbing,
                  lengthFrames: 48000,
                ),
              ]),
            );
            await setUpHold(TrackHold.clearTrack);
            transport.press(PedalButton.track3, down: true);
            await pumpEventQueue();
            await until(() => clears.isNotEmpty);
            expect(clears.map((c) => c.channel), [2]);
            transport.press(PedalButton.track3, down: false);
            await pumpEventQueue();
            expect(anyMute, isFalse);
          },
        );

        test('a mode change cancels the clear and the mute', () async {
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await until(() => fills().isNotEmpty);
          cubit.setMode(InteractionMode.record);
          await Future<void>.delayed(const Duration(milliseconds: 1000));
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          expect(clears, isEmpty);
          expect(anyMute, isFalse);
          expect(fills().last, const ClearHoldMessage());
        });

        test('a take lock cancels the clear and the mute', () async {
          await setUpHold(TrackHold.clearTrack);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          await until(() => fills().isNotEmpty);
          takeIsLocked = true;
          await Future<void>.delayed(const Duration(milliseconds: 1000));
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          expect(clears, isEmpty);
          expect(anyMute, isFalse);
          expect(fills().last, const ClearHoldMessage());
        });

        test('Song: a section that is capturing is not cleared', () async {
          setEngine(
            _tracksWith(const [Track(channel: 2, state: TrackState.recording)]),
            looperMode: LooperMode.song,
          );
          await setUpHold(TrackHold.clearTrack);
          await hold(PedalButton.track3, ms: 1300);
          expect(clears, isEmpty);
          expect(fills(), isEmpty);
          expect(anyMute, isFalse);
        });

        test('with Arm overdub, the mute stays on contact and the hold does '
            'nothing', () async {
          await setUpHold(TrackHold.armOverdub);
          transport.press(PedalButton.track3, down: true);
          await pumpEventQueue();
          verify(() => looper.setMute(muted: true, channel: 2)).called(1);
          await Future<void>.delayed(const Duration(milliseconds: 1300));
          transport.press(PedalButton.track3, down: false);
          await pumpEventQueue();
          verifyNever(
            () => looper.record(
              channel: any(named: 'channel'),
              resume: any(named: 'resume'),
            ),
          );
          expect(clears, isEmpty);
          expect(fills(), isEmpty);
        });
      });

      test('setup Save is durable before new gestures become live', () async {
        final next = cubit.state.pedalSetup.copyWith(
          modePress: InteractionMode.fx,
          trackHold: TrackHold.clearTrack,
        );
        await cubit.setPedalSetup(next);
        expect(cubit.state.pedalSetup, next);
        expect(await settings.loadPedalSetup(), next.encode());
        await cubit.load();
        expect(cubit.state.pedalSetup, next);
      });

      test('a light chosen while a pedal is held shows at once and keeps the '
          'press', () async {
        transport.press(PedalButton.undo, down: true);
        await pumpEventQueue();
        final held = transport.lastFrame!;
        expect(held.isOn(PedalButton.undo), isTrue);
        const cyan = PedalColor(0, 213, 255);
        cubit.changePedalLights(
          (lights) => lights.withColour(PedalLight.pressed, cyan),
        );
        await pumpEventQueue();
        final recolored = transport.lastFrame!;
        expect(recolored.onMask, held.onMask);
        expect(held.colorFor(PedalButton.undo), ledWhite);
        expect(recolored.colorFor(PedalButton.undo), cyan);
        expect(
          await settings.loadPedalSetup(),
          cubit.state.pedalSetup.encode(),
        );
        transport.press(PedalButton.undo, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame!.isOn(PedalButton.undo), isFalse);
      });

      test('a light that cannot be saved is not shown', () async {
        await cubit.load();
        final before = transport.lastFrame!;
        setupStore.refuseSetup = true;
        cubit.changePedalLights(
          (lights) => lights.withColour(PedalLight.selected, ledRed),
        );
        await pumpEventQueue();
        expect(transport.lastFrame, before);
        expect(cubit.state.pedalSetup.leds, const PedalLedMap());
      });

      test('a light chosen during a MODE press keeps the press', () async {
        await cubit.load();
        transport.press(PedalButton.mode, down: true);
        await pumpEventQueue();
        cubit.changePedalLights(
          (lights) => lights.withColour(PedalLight.pressed, ledRed),
        );
        await pumpEventQueue();
        transport.press(PedalButton.mode, down: false);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('saving an older draft keeps the lights and colours chosen '
          'since', () async {
        await cubit.load();
        final draft = cubit.state.pedalSetup.copyWith(
          trackHold: TrackHold.clearTrack,
        );
        cubit
          ..changePedalLights(
            (lights) => lights.withColour(PedalLight.playing, ledAmber),
          )
          ..changePedalColours(
            (colours) => colours.withSet(PedalColourSet.allWhite),
          );
        await cubit.setPedalSetup(draft);
        final now = cubit.state.pedalSetup;
        expect(now.trackHold, TrackHold.clearTrack);
        expect(now.leds.of(PedalLight.playing), ledAmber);
        expect(now.colours.set, PedalColourSet.allWhite);
      });

      test('changing one part from an older draft keeps the lights and '
          'colours chosen since', () async {
        await cubit.load();
        final draft = cubit.state.pedalSetup;
        cubit
          ..changePedalLights(
            (lights) => lights.withColour(PedalLight.playing, ledAmber),
          )
          ..changePedalColours(
            (colours) => colours.withSet(PedalColourSet.allWhite),
          );
        await cubit.changePedalSetup(
          (_) => draft.copyWith(trackHold: TrackHold.clearTrack),
        );
        final now = cubit.state.pedalSetup;
        expect(now.trackHold, TrackHold.clearTrack);
        expect(now.leds.of(PedalLight.playing), ledAmber);
        expect(now.colours.set, PedalColourSet.allWhite);
        expect(await settings.loadPedalSetup(), now.encode());
      });

      test('a press of a pedal lit in the pressed colour keeps it lit in '
          'that colour', () async {
        await cubit.load();
        cubit.changePedalLights(
          (lights) => lights.withColour(PedalLight.pressed, ledRed),
        );
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        await pumpEventQueue();
        expect(transport.lastFrame!.colorFor(PedalButton.track1), ledRed);
        transport.press(PedalButton.track1, down: true);
        await pumpEventQueue();
        expect(transport.lastFrame!.isOn(PedalButton.track1), isTrue);
        expect(transport.lastFrame!.colorFor(PedalButton.track1), ledRed);
        transport.press(PedalButton.track1, down: false);
        await pumpEventQueue();
      });

      test(
        'Save waits for an older boot read before publishing its setup',
        () async {
          const old = PedalSetup();
          const next = PedalSetup(modePress: InteractionMode.fx);
          await settings.savePedalSetup(old.encode());
          setupStore
            ..setupReadGate = Completer<void>()
            ..setupReadSampled = Completer<void>();
          final loading = cubit.load();
          await setupStore.setupReadSampled!.future;
          final saving = cubit.setPedalSetup(next);
          await pumpEventQueue();
          setupStore.setupReadGate!.complete();
          await loading;
          await saving;
          expect(cubit.state.pedalSetup, next);
          expect(await settings.loadPedalSetup(), next.encode());
        },
      );

      test(
        'storage refusal keeps the prior live setup and its gestures',
        () async {
          await cubit.load();
          final prior = cubit.state.pedalSetup;
          setupStore.refuseSetup = true;
          await expectLater(
            cubit.setPedalSetup(prior.copyWith(modePress: InteractionMode.fx)),
            throwsException,
          );
          expect(cubit.state.pedalSetup, prior);
          expect(await settings.loadPedalSetup(), prior.encode());
          await stomp(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.mute);
        },
      );

      test('a boot that cannot store the default setup plays it anyway, and '
          'leaves nothing stored for the next boot to read (#1908)', () async {
        setupStore.refuseSetup = true;
        await cubit.load();
        expect(cubit.state.pedalSetup, PedalSetup.fresh);
        expect(cubit.state.pedalSetupPersistenceUncertain, isFalse);
        expect(await settings.loadPedalSetup(), isNull);
      });

      test(
        'write-then-throw restores the saved setup without changing gestures',
        () async {
          final prior = cubit.state.pedalSetup;
          await settings.savePedalSetup(prior.encode());
          setupStore.failAfterSetupWrite = true;

          await expectLater(
            cubit.setPedalSetup(prior.copyWith(modePress: InteractionMode.fx)),
            throwsA(
              isA<PedalSetupSaveException>().having(
                (error) => error.checkpointRestored,
                'restored',
                isTrue,
              ),
            ),
          );
          expect(cubit.state.pedalSetup, prior);
          expect(await settings.loadPedalSetup(), prior.encode());
          await stomp(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.mute);
        },
      );

      test('failed checkpoint restore remains visible until same-value Save '
          'repairs storage', () async {
        final prior = cubit.state.pedalSetup;
        await settings.savePedalSetup(prior.encode());
        setupStore
          ..failAfterSetupWrite = true
          ..refuseSetupValue = prior.encode();

        await expectLater(
          cubit.setPedalSetup(prior.copyWith(modePress: InteractionMode.fx)),
          throwsA(
            isA<PedalSetupSaveException>().having(
              (error) => error.checkpointRestored,
              'checkpoint restored',
              isFalse,
            ),
          ),
        );
        expect(cubit.state.pedalSetup, prior);
        expect(cubit.state.pedalSetupPersistenceUncertain, isTrue);
        expect(await settings.loadPedalSetup(), isNot(prior.encode()));

        setupStore.refuseSetupValue = null;
        await cubit.setPedalSetup(prior);
        expect(cubit.state.pedalSetupPersistenceUncertain, isFalse);
        expect(await settings.loadPedalSetup(), prior.encode());
      });

      test(
        'an explicitly malformed saved action is inert until deliberate Save',
        () async {
          await settings.savePedalSetup('{"modePress":"sideways"}');
          await cubit.load();
          expect(cubit.state.pedalSetupUnavailable, isTrue);
          expect(cubit.state.pedalSetup, const PedalSetup());
          await stomp(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.record);

          await cubit.setPedalSetup(const PedalSetup());
          expect(cubit.state.pedalSetupUnavailable, isFalse);
          expect(await settings.loadPedalSetup(), const PedalSetup().encode());
          await stomp(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.mute);
        },
      );

      test('Pedal colours leave a setup that failed to read as '
          'it is', () async {
        const stored = '{"modePress":"sideways"}';
        await settings.savePedalSetup(stored);
        await cubit.load();
        expect(cubit.state.pedalSetupUnavailable, isTrue);
        cubit.changePedalColours(
          (colours) => colours.withSet(PedalColourSet.allWhite),
        );
        await pumpEventQueue();
        expect(await settings.loadPedalSetup(), stored);
        expect(cubit.state.pedalSetupUnavailable, isTrue);
      });

      test('Pedal colours save only the colours, on the saved '
          'setup', () async {
        const saved = PedalSetup(
          modePress: InteractionMode.fx,
          trackHold: TrackHold.clearTrack,
        );
        await settings.savePedalSetup(saved.encode());
        // Chosen before the boot read has finished.
        cubit.changePedalColours(
          (colours) => colours.withSet(PedalColourSet.allWhite),
        );
        await pumpEventQueue();
        await cubit.load();
        await pumpEventQueue();
        final now = PedalSetup.decode((await settings.loadPedalSetup())!);
        expect(now.modePress, InteractionMode.fx);
        expect(now.trackHold, TrackHold.clearTrack);
        expect(now.colours.set, PedalColourSet.allWhite);
        expect(cubit.state.pedalSetup, now);
      });

      test(
        'a malformed Track Hold cannot become default Arm overdub',
        () async {
          await settings.savePedalSetup(
            '{"trackHold":"future-unknown-action"}',
          );
          await cubit.load();
          expect(cubit.state.pedalSetupUnavailable, isTrue);
          setEngine(
            _tracksWith(const [
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );

          transport.press(PedalButton.track2, down: true);
          await pumpEventQueue();
          clearInteractions(looper);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          verifyNever(() => looper.record(channel: 1));
          transport.press(PedalButton.track2, down: false);
          await pumpEventQueue();
        },
      );

      test('Save retires the previous pending gesture', () async {
        transport.press(PedalButton.mode, down: true);
        await pumpEventQueue();
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.copyWith(modePress: InteractionMode.fx),
        );
        transport.press(PedalButton.mode, down: false);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.record);
      });
    });

    group('Custom controls', () {
      Future<void> stomp(PedalButton button) async {
        transport
          ..press(button, down: true)
          ..press(button, down: false);
        await pumpEventQueue();
      }

      Future<void> assign(
        PedalButton button,
        ControlGesturePair pair, {
        int bank = 0,
      }) async {
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.withCustom(button, bank: bank, pair: pair),
        );
        cubit.setMode(InteractionMode.custom);
      }

      test(
        'unassigned controls do nothing; MODE exits and BANK pages',
        () async {
          cubit.setMode(InteractionMode.custom);
          await stomp(PedalButton.undo);
          await stomp(PedalButton.clear);
          verifyNever(() => looper.undo(channel: any(named: 'channel')));
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
          await stomp(PedalButton.bank);
          expect(cubit.state.activeBank, 1);
          await stomp(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.record);
        },
      );

      test(
        'Press-only fires on contact; paired Press waits for release',
        () async {
          await assign(
            PedalButton.undo,
            const ControlGesturePair(press: CommandAction(ControlCommand.undo)),
          );
          transport.press(PedalButton.undo, down: true);
          await pumpEventQueue();
          verify(() => looper.undo()).called(1);
          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();

          await assign(
            PedalButton.undo,
            const ControlGesturePair(
              press: CommandAction(ControlCommand.undo),
              hold: CommandAction(ControlCommand.redo),
            ),
          );
          transport.press(PedalButton.undo, down: true);
          await pumpEventQueue();
          verifyNever(() => looper.undo(channel: any(named: 'channel')));
          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();
          verify(() => looper.undo()).called(1);
        },
      );

      test('Hold fires once and suppresses paired Press on release', () async {
        await assign(
          PedalButton.undo,
          const ControlGesturePair(
            press: CommandAction(ControlCommand.undo),
            hold: CommandAction(ControlCommand.redo),
          ),
        );
        transport.press(PedalButton.undo, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        await pumpEventQueue();
        transport.press(PedalButton.undo, down: false);
        await pumpEventQueue();
        verify(() => looper.redo()).called(1);
        verifyNever(() => looper.undo(channel: any(named: 'channel')));
      });

      test('selected Hold follows new cursor at fire', () async {
        await assign(
          PedalButton.stop,
          const ControlGesturePair(
            hold: TrackOperationAction(
              operation: TrackOperation.clear,
              scope: SelectedTrackScope(),
            ),
          ),
        );
        transport.press(PedalButton.stop, down: true);
        await pumpEventQueue();
        cubit.selectTrack(2);
        await Future<void>.delayed(const Duration(milliseconds: 850));
        await pumpEventQueue();
        verify(() => looper.clear(channel: 2)).called(1);
        transport.press(PedalButton.stop, down: false);
        await pumpEventQueue();
      });

      test("a Clear Hold fills the held pedal's pill (#1534)", () async {
        await assign(
          PedalButton.stop,
          const ControlGesturePair(
            hold: TrackOperationAction(
              operation: TrackOperation.clear,
              scope: FixedTrackScope(1),
            ),
          ),
        );
        await assign(
          PedalButton.undo,
          const ControlGesturePair(hold: CommandAction(ControlCommand.redo)),
        );
        transport.sent.clear();
        List<ClearHoldMessage> fills() =>
            transport.sent.whereType<ClearHoldMessage>().toList();

        // Another Hold fills nothing.
        transport.press(PedalButton.undo, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        transport.press(PedalButton.undo, down: false);
        await pumpEventQueue();
        expect(fills(), isEmpty);

        transport.press(PedalButton.stop, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(fills().first, const ClearHoldMessage(button: PedalButton.stop));
        expect(fills().last.button, PedalButton.stop);
        expect(fills().last.progress, greaterThan(0));
        await Future<void>.delayed(const Duration(milliseconds: 650));
        await pumpEventQueue();
        verify(() => looper.clear(channel: 1)).called(1);
        expect(
          fills(),
          contains(
            const ClearHoldMessage(button: PedalButton.stop, progress: 255),
          ),
        );
        transport.press(PedalButton.stop, down: false);
        await pumpEventQueue();

        // A bank change mid-hold to a Hold that does not clear ends the fill:
        // the Hold is looked up again when it fires.
        await assign(
          PedalButton.track2,
          const ControlGesturePair(
            hold: TrackOperationAction(
              operation: TrackOperation.clear,
              scope: FixedTrackScope(1),
            ),
          ),
        );
        await assign(
          PedalButton.track2,
          const ControlGesturePair(hold: CommandAction(ControlCommand.redo)),
          bank: 1,
        );
        transport.sent.clear();
        transport.press(PedalButton.track2, down: true);
        await pumpEventQueue();
        expect(fills().last.button, PedalButton.track2);
        cubit.browseBank(1);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(fills().last, const ClearHoldMessage());
        await Future<void>.delayed(const Duration(milliseconds: 800));
        expect(fills().where((m) => m.progress == 255), isEmpty);
        transport.press(PedalButton.track2, down: false);
        await pumpEventQueue();
        cubit.browseBank(0);

        // Clear all fills too.
        await assign(
          PedalButton.undo,
          const ControlGesturePair(
            hold: CommandAction(ControlCommand.clearAll),
          ),
        );
        transport.sent.clear();
        transport.press(PedalButton.undo, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(fills().last.button, PedalButton.undo);
        transport.press(PedalButton.undo, down: false);
        await pumpEventQueue();
        expect(fills().last, const ClearHoldMessage());
      });

      test('bank switch resolves current bank at fire', () async {
        await assign(
          PedalButton.track1,
          const ControlGesturePair(press: CommandAction(ControlCommand.undo)),
        );
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.withCustom(
            PedalButton.track1,
            bank: 1,
            pair: const ControlGesturePair(
              press: CommandAction(ControlCommand.redo),
            ),
          ),
        );
        cubit.setMode(InteractionMode.custom);
        await stomp(PedalButton.track1);
        verify(() => looper.undo()).called(1);
        cubit.browseBank(1);
        await stomp(PedalButton.track1);
        verify(() => looper.redo()).called(1);
      });

      test('changed assignment and take lock retire pending Hold', () async {
        await assign(
          PedalButton.undo,
          const ControlGesturePair(
            press: CommandAction(ControlCommand.undo),
            hold: CommandAction(ControlCommand.redo),
          ),
        );
        transport.press(PedalButton.undo, down: true);
        await pumpEventQueue();
        await cubit.setPedalSetup(
          cubit.state.pedalSetup.withCustom(
            PedalButton.undo,
            bank: 0,
            pair: const ControlGesturePair(
              press: CommandAction(ControlCommand.clearAll),
            ),
          ),
        );
        transport.press(PedalButton.undo, down: false);
        await pumpEventQueue();
        verifyNever(() => looper.clearAll(any()));
        verifyNever(() => looper.undo(channel: any(named: 'channel')));

        await assign(
          PedalButton.undo,
          const ControlGesturePair(press: CommandAction(ControlCommand.undo)),
        );
        takeIsLocked = true;
        await stomp(PedalButton.undo);
        verifyNever(() => looper.undo(channel: any(named: 'channel')));
      });

      test(
        'an on/off function stays dark while off; live Mute drives LED',
        () async {
          await assign(
            PedalButton.track1,
            const ControlGesturePair(
              press: TrackOperationAction(
                operation: TrackOperation.mute,
                scope: SelectedTrackScope(),
              ),
            ),
          );
          await pumpEventQueue();
          expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.off);
          setEngine(_tracksWith(const [Track(muted: true)]));
          await pumpEventQueue();
          expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.blue);
          cubit.selectTrack(1);
          await pumpEventQueue();
          expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.off);
        },
      );

      test('a pedal is on for something it does once, dim while what it '
          'switches is off, and dark with nothing to switch', () async {
        Future<PedalStateFrame> frameFor(
          ControlGesturePair pair, [
          Track track = const Track(
            state: TrackState.playing,
            lengthFrames: 48000,
          ),
        ]) async {
          await assign(PedalButton.track1, pair);
          setEngine(_tracksWith([track]));
          await pumpEventQueue();
          return transport.lastFrame!;
        }

        const scope = FixedTrackScope(0);
        for (final operation in TrackOperation.values) {
          final switches = const {
            TrackOperation.mute,
            TrackOperation.solo,
            TrackOperation.fade,
            TrackOperation.reverse,
          }.contains(operation);
          final pair = ControlGesturePair(
            press: TrackOperationAction(operation: operation, scope: scope),
          );
          final recorded = await frameFor(pair);
          expect(
            recorded.isDim(PedalButton.track1),
            switches,
            reason: operation.name,
          );
          expect(recorded.isOn(PedalButton.track1), !switches);
          final empty = await frameFor(pair, const Track());
          expect(
            empty.isLit(PedalButton.track1),
            !switches,
            reason: '${operation.name} on an empty track',
          );
        }
        for (final (action, on) in const <(ControlAction, bool?)>[
          (CommandAction(ControlCommand.stop), true),
          (CommandAction(ControlCommand.undo), true),
          (CommandAction(ControlCommand.tapTempo), true),
          (CommandAction(ControlCommand.recordPerformance), false),
          (ModeAction(InteractionMode.fade), true),
          (SelectTrackAction(1), null),
          (UnavailableAction('future:thing'), null),
        ]) {
          final frame = await frameFor(ControlGesturePair(press: action));
          expect(
            frame.isDim(PedalButton.track1),
            on == false,
            reason: action.key,
          );
          expect(
            frame.isOn(PedalButton.track1),
            on ?? false,
            reason: action.key,
          );
        }
        final half = await frameFor(
          const ControlGesturePair(
            press: SelectTrackAction(1),
            hold: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: scope,
            ),
          ),
        );
        final on = const PedalColours().of(PedalButton.track1)!;
        expect(
          half.colorFor(PedalButton.track1),
          PedalColor(on.r ~/ 2, on.g ~/ 2, on.b ~/ 2),
        );
      });

      test('Reverse on a pedal is dark while its track overdubs', () async {
        await assign(
          PedalButton.track1,
          const ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.reverse,
              scope: FixedTrackScope(0),
            ),
          ),
        );
        Future<PedalStateFrame> at({required bool reversed}) async {
          setEngine(
            _tracksWith([
              Track(
                state: TrackState.overdubbing,
                lengthFrames: 48000,
                reversed: reversed,
              ),
            ]),
          );
          await pumpEventQueue();
          return transport.lastFrame!;
        }

        expect((await at(reversed: false)).isLit(PedalButton.track1), isFalse);
        expect((await at(reversed: true)).isOn(PedalButton.track1), isTrue);
      });

      test('Record/Play shows the loop on whichever pedal it is', () async {
        const recordPlay = CommandAction(ControlCommand.recordPlay);
        await assign(
          PedalButton.track2,
          const ControlGesturePair(press: recordPlay),
        );
        await assign(
          PedalButton.track3,
          const ControlGesturePair(hold: recordPlay),
        );
        for (final (state, colour) in [
          (TrackState.recording, ledRed),
          (TrackState.overdubbing, ledAmber),
          (TrackState.playing, ledGreen),
          (TrackState.stopped, ledGreen),
          (TrackState.empty, const PedalColor(0, 0, 0)),
        ]) {
          setEngine(
            _tracksWith([
              Track(
                state: state,
                lengthFrames: state == TrackState.empty ? 0 : 48000,
              ),
            ]),
          );
          await pumpEventQueue();
          expect(
            transport.lastFrame!.colorFor(PedalButton.track2),
            colour,
            reason: state.name,
          );
          expect(
            transport.lastFrame!.colorFor(PedalButton.track3),
            colour,
            reason: '${state.name}, on the Hold alone',
          );
        }
      });

      test('a Hold with no on and off leaves the Press on/off light', () async {
        await assign(
          PedalButton.track1,
          const ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: FixedTrackScope(0),
            ),
            hold: CommandAction(ControlCommand.tapTempo),
          ),
        );
        when(() => looper.tapTempo()).thenReturn(EngineResult.ok);
        setEngine(_tracksWith(const [Track(muted: true)]));
        transport.press(PedalButton.track1, down: true);
        await Future<void>.delayed(const Duration(milliseconds: 850));
        transport.press(PedalButton.track1, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame!.isOn(PedalButton.track1), isTrue);
        setEngine(_tracksWith(const [Track()]));
        await pumpEventQueue();
        expect(transport.lastFrame!.isOn(PedalButton.track1), isFalse);
      });

      test('a Press that acts once keeps its light on whatever the Hold '
          'switches', () async {
        await assign(
          PedalButton.track1,
          const ControlGesturePair(
            press: CommandAction(ControlCommand.tapTempo),
            hold: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: FixedTrackScope(0),
            ),
          ),
        );
        setEngine(_tracksWith(const [Track(muted: true)]));
        await pumpEventQueue();
        expect(transport.lastFrame!.isOn(PedalButton.track1), isTrue);
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        await pumpEventQueue();
        expect(transport.lastFrame!.isOn(PedalButton.track1), isTrue);
      });

      test('a refused Custom Record/Play goes dark again', () async {
        await assign(
          PedalButton.stop,
          const ControlGesturePair(
            press: CommandAction(ControlCommand.recordPlay),
          ),
        );
        when(() => looper.record(channel: any(named: 'channel')))
            .thenReturn(EngineResult.notReady);

        transport.press(PedalButton.stop, down: true);
        await pumpEventQueue();

        verify(() => looper.record(channel: any(named: 'channel'))).called(1);
        // Every press lights at once, refused or not.
        expect(transport.lastFrame?.colorFor(PedalButton.stop), ledWhite);
        transport.press(PedalButton.stop, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame?.isLit(PedalButton.stop), isFalse);
      });

      test('a refused Custom Clear All goes back to its own light', () async {
        await assign(
          PedalButton.stop,
          const ControlGesturePair(
            press: CommandAction(ControlCommand.clearAll),
          ),
        );
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        when(() => looper.clearAll(any())).thenReturn(EngineResult.notReady);

        transport.press(PedalButton.stop, down: true);
        await pumpEventQueue();

        verify(() => looper.clearAll([0])).called(1);
        expect(transport.lastFrame?.colorFor(PedalButton.stop), ledWhite);
        transport.press(PedalButton.stop, down: false);
        await pumpEventQueue();
        expect(
          transport.lastFrame?.colorFor(PedalButton.stop),
          const PedalColours().of(PedalButton.stop),
        );
      });

      test(
        'normal Stop lights while held, refused or not; link loss clears it',
        () async {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          cubit.setMode(InteractionMode.record);
          when(
            () => looper.setMute(
              muted: any(named: 'muted'),
              channel: any(named: 'channel'),
              byStop: any(named: 'byStop'),
            ),
          ).thenReturn(EngineResult.notReady);
          transport.press(PedalButton.stop, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);
          transport.press(PedalButton.stop, down: false);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);

          when(
            () => looper.setMute(
              muted: any(named: 'muted'),
              channel: any(named: 'channel'),
              byStop: any(named: 'byStop'),
            ),
          ).thenReturn(EngineResult.ok);
          transport.press(PedalButton.stop, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);

          transport.emit(
            const HelloMessage(
              protocolVersion: PedalLinkCodec.protocolVersion + 1,
              firmwareMajor: 1,
              firmwareMinor: 0,
            ),
          );
          await pumpEventQueue();
          transport.hello();
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);
        },
      );

      test('Mute Stop refusal lights only while held', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit.setMode(InteractionMode.mute);
        when(() => looper.stopTrack(channel: any(named: 'channel')))
            .thenReturn(EngineResult.notReady);
        transport.press(PedalButton.stop, down: true);
        await pumpEventQueue();
        verify(() => looper.stopTrack(channel: any(named: 'channel')))
            .called(1);
        expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);
        transport.press(PedalButton.stop, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);
      });

      test(
        'an unbound FX Stop does nothing but still lights while held',
        () async {
          trackChains[0] = [BuiltInEffect(type: TrackEffectType.drive)];
          cubit.setMode(InteractionMode.fx);
          transport.press(PedalButton.stop, down: true);
          await pumpEventQueue();
          verifyNever(
            () => looper.setTrackChainEnabled(
              channel: any(named: 'channel'),
              enabled: any(named: 'enabled'),
            ),
          );
          expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);
          transport.press(PedalButton.stop, down: false);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);
        },
      );

      test('a session load cancels a gesture in flight (SEG-197)', () async {
        await assign(
          PedalButton.track1,
          const ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: FixedTrackScope(0),
            ),
            hold: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: FixedTrackScope(1),
            ),
          ),
        );
        final bindings = cubit.state.bindings;
        // A press in flight when a session loads fires neither its Hold nor
        // its Press.
        clearInteractions(looper);
        transport.press(PedalButton.track1, down: true);
        await pumpEventQueue();
        sessions.sessionLoaded();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        transport.press(PedalButton.track1, down: false);
        await pumpEventQueue();
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        );
        // The pedal map is the console's, as before (SEG-197).
        expect(cubit.state.bindings, bindings);
      });

      test('Hold LED follows fired function, not unrelated Press', () async {
        await assign(
          PedalButton.track1,
          const ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: FixedTrackScope(0),
            ),
            hold: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: FixedTrackScope(1),
            ),
          ),
        );
        transport.press(PedalButton.track1, down: true);
        await pumpEventQueue();
        expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.off);
        await Future<void>.delayed(const Duration(milliseconds: 850));
        setEngine(_tracksWith(const [Track(channel: 1, muted: true)]));
        await pumpEventQueue();
        expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.blue);
        expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.blue);
        // Held, the pedal shows the pressed light; released, its own colour.
        expect(transport.lastFrame?.colorFor(PedalButton.track1), ledWhite);
        transport.press(PedalButton.track1, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.blue);
        expect(
          transport.lastFrame?.colorFor(PedalButton.track1),
          const PedalColours().of(PedalButton.track1),
        );
      });

      test(
        'shared Custom transport light follows its live target on both banks',
        () async {
          await assign(
            PedalButton.stop,
            const ControlGesturePair(
              press: TrackOperationAction(
                operation: TrackOperation.mute,
                scope: FixedTrackScope(0),
              ),
            ),
          );
          expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);
          transport.press(PedalButton.stop, down: true);
          await pumpEventQueue();
          setEngine(_tracksWith(const [Track(muted: true)]));
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);
          transport.press(PedalButton.stop, down: false);
          await pumpEventQueue();
          cubit.browseBank(1);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);
          expect(transport.lastFrame?.isOn(PedalButton.bank), isTrue);
        },
      );
      test(
        'Custom transport selected light retargets after contact ends',
        () async {
          await assign(
            PedalButton.stop,
            const ControlGesturePair(
              press: TrackOperationAction(
                operation: TrackOperation.mute,
                scope: SelectedTrackScope(),
              ),
            ),
          );
          transport.press(PedalButton.stop, down: true);
          await pumpEventQueue();
          setEngine(_tracksWith(const [Track(muted: true)]));
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isTrue);
          transport.press(PedalButton.stop, down: false);
          await pumpEventQueue();
          cubit.selectTrack(1);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);
        },
      );
    });

    // The FX-mode button matrix: every one of the ten controls is defined,
    // and the three inert ones are proven inert (A2/A4) — a stray stomp must
    // never erase the set.
    group('FX mode', () {
      /// Presses and releases [button] on the wire, letting the decoded event
      /// reach the cubit.
      Future<void> stomp(PedalButton button) async {
        transport
          ..press(button, down: true)
          ..press(button, down: false);
        await pumpEventQueue();
      }

      /// Holds [button] past the 800 ms long-press threshold, then releases.
      /// Real delays (not fake_async) — the wire events reach the cubit
      /// through the repository's stream, which a fake clock cannot pump.
      Future<void> hold(PedalButton button) async {
        transport.press(button, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        transport.press(button, down: false);
        await pumpEventQueue();
      }

      setUp(() {
        setEngine(_emptyTracks());
        cubit.setMode(InteractionMode.fx);
      });

      test('a track stomp toggles that track Track-stage chain', () async {
        await stomp(PedalButton.track1);
        verify(() => looper.setTrackChainEnabled(channel: 0, enabled: false))
            .called(1);

        await stomp(PedalButton.track1);
        verify(() => looper.setTrackChainEnabled(channel: 0, enabled: true))
            .called(1);
      });

      test('track stomps are bank-aware (A3): bank B stomps 4..7', () async {
        cubit.browseBank(1);
        await stomp(PedalButton.track2);
        verify(() => looper.setTrackChainEnabled(channel: 5, enabled: false))
            .called(1);
        verifyNever(
          () => looper.setTrackChainEnabled(channel: 1, enabled: false),
        );
      });

      test(
        'a stomp persists the chain envelope so a reboot keeps it',
        () async {
          await stomp(PedalButton.track1);
          expect(await settings.loadTrackFxChain(0), isNotNull);
        },
      );

      test('Stop keeps its job in FX mode: it stops the loops and changes '
          'no chain (FxPedals)', () async {
        trackChains[1] = [BuiltInEffect(type: TrackEffectType.drive)];
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );

        await stomp(PedalButton.stop);

        verify(() => looper.stopTrack()).called(1);
        expect(chainEnabled, isEmpty);
        expect(cubit.state.mode, InteractionMode.fx);
      });

      test('stop() in FX mode stops the loops too', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit.stop();
        await pumpEventQueue();
        verify(() => looper.stopTrack()).called(1);
      });

      test('Track FX off and Track FX on run from any assigned control, '
          'and off leaves a track with NO chain alone', () async {
        trackChains[1] = [BuiltInEffect(type: TrackEffectType.drive)];
        trackChains[5] = [BuiltInEffect(type: TrackEffectType.reverb)];
        // A stale bypass on a chain-less track, the state "on" exists to cure.
        chainEnabled[2] = false;
        await cubit.setPedalSetup(
          cubit.state.pedalSetup
              .withCustom(
                PedalButton.stop,
                bank: 0,
                pair: const ControlGesturePair(
                  press: CommandAction(ControlCommand.trackFxOff),
                ),
              )
              .withCustom(
                PedalButton.undo,
                bank: 0,
                pair: const ControlGesturePair(
                  press: CommandAction(ControlCommand.trackFxOn),
                ),
              ),
        );
        cubit.setMode(InteractionMode.custom);

        await stomp(PedalButton.stop);
        // A bypass persisted for an empty chain would silently mute the
        // effects added to that track later: only the real chains flip.
        expect(chainEnabled, {1: false, 2: false, 5: false});
        for (final channel in [0, 2, 3, 4, 6, 7]) {
          expect(await settings.loadTrackFxChain(channel), isNull);
        }

        await stomp(PedalButton.undo);
        // On is "all on", the empties included: a chain-less track can carry
        // a stale bypass this is the cure for.
        expect(chainEnabled, {1: true, 2: true, 5: true});
      });

      test(
        'Stop in Rec/Mute mode still acts on the PRESS (no gesture split)',
        () async {
          cubit.setMode(InteractionMode.record);
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          transport.press(PedalButton.stop, down: true);
          await pumpEventQueue();
          verify(() => looper.setMute(muted: true, byStop: true)).called(1);
        },
      );

      test('Clear is INERT — a stray stomp never erases the set', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        await stomp(PedalButton.clear);
        verifyNever(() => looper.clear(channel: any(named: 'channel')));
        expect(cubit.state.mode, InteractionMode.fx); // no home-and-reset
      });

      test('Rec/Play keeps its job in FX mode: it records the selected '
          'track (FxPedals)', () async {
        await stomp(PedalButton.recPlay);
        verify(() => looper.record()).called(1);
        expect(cubit.state.mode, InteractionMode.fx);
      });

      test(
        'Undo keeps its job in FX mode: a tap undoes, a hold redoes',
        () async {
          await stomp(PedalButton.undo);
          verify(() => looper.undo()).called(1);
          await hold(PedalButton.undo);
          verify(() => looper.redo()).called(1);
        },
      );

      test('Bank still switches banks', () async {
        await stomp(PedalButton.bank);
        expect(cubit.state.activeBank, 1);
        expect(cubit.state.cursor, 0); // the selection stays (#1960)
      });

      test('the encoder still drives master gain', () async {
        // EncoderNavigation routes a stage turn here (#1276).
        cubit.encoderTurned(4);
        await pumpEventQueue();
        verify(() => looper.setMasterGain(any())).called(1);
      });

      test('a MODE hold only exits the FX door, on contact, without arming '
          'performance', () async {
        await hold(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.record);
        expect(performance.armedDirectory, isNull);
      });

      test('MODE is the FX face Exit: back to the mode FX was entered '
          'from, on contact (pen 10/03)', () async {
        transport.press(PedalButton.mode, down: true);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.record);
        transport.press(PedalButton.mode, down: false);
        await pumpEventQueue();

        cubit
          ..setMode(InteractionMode.mute)
          ..setMode(InteractionMode.fx);
        await stomp(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('toggleTrackChain ignores out-of-range channels', () {
        cubit
          ..toggleTrackChain(-1)
          ..toggleTrackChain(8);
        verifyNever(
          () => looper.setTrackChainEnabled(
            channel: any(named: 'channel'),
            enabled: any(named: 'enabled'),
          ),
        );
      });

      test(
        'Track FX off over already-disabled chains writes nothing twice',
        () async {
          trackChains[1] = [BuiltInEffect(type: TrackEffectType.drive)];
          await cubit.setPedalSetup(
            cubit.state.pedalSetup.withCustom(
              PedalButton.stop,
              bank: 0,
              pair: const ControlGesturePair(
                press: CommandAction(ControlCommand.trackFxOff),
              ),
            ),
          );
          cubit.setMode(InteractionMode.custom);
          await stomp(PedalButton.stop);
          await stomp(PedalButton.stop);
          verify(() => looper.setTrackChainEnabled(channel: 1, enabled: false))
              .called(1);
        },
      );
    });

    group('cursor / bank', () {
      test('selectTrack moves the cursor into its bank', () {
        cubit.selectTrack(5);
        expect(cubit.state.cursor, 5);
        expect(cubit.state.activeBank, 1);
        expect(cubit.state.bankBaseChannel, 4);
        expect(cubit.state.bankContains(5), isTrue);
        expect(cubit.state.bankContains(2), isFalse);
      });

      test('selectTrack ignores out-of-range channels', () {
        cubit
          ..selectTrack(-1)
          ..selectTrack(8);
        expect(cubit.state.cursor, 0);
      });

      test('browseBank reveals the bank WITHOUT moving the cursor', () {
        cubit.browseBank(1);
        expect(cubit.state.activeBank, 1);
        expect(cubit.state.cursor, 0); // browse only

        cubit
          ..browseBank(-1)
          ..browseBank(2);
        expect(cubit.state.activeBank, 1); // out-of-range ignored
      });

      test('toggleBank switches the bank and keeps the cursor (#1960)', () {
        cubit
          ..selectTrack(2)
          ..toggleBank();
        expect(cubit.state.activeBank, 1);
        expect(cubit.state.cursor, 2);

        cubit.toggleBank();
        expect(cubit.state.activeBank, 0);
        expect(cubit.state.cursor, 2);
      });
    });

    group('each foot mode keeps its own bank (SEG-241)', () {
      /// The bank in view, which every frame the pedal gets agrees with.
      Future<int> bank() async {
        await pumpEventQueue();
        expect(transport.lastFrame?.activeBank, cubit.state.activeBank);
        return cubit.state.activeBank;
      }

      test(
        'Custom on B leaves the tracks on A, and opens on B again',
        () async {
          cubit
            ..setMode(InteractionMode.custom)
            ..toggleBank();
          expect(await bank(), 1);
          cubit.setMode(InteractionMode.record);
          expect(await bank(), 0);
          cubit.setMode(InteractionMode.custom);
          expect(await bank(), 1);
        },
      );

      test('Record and Mute share their bank', () async {
        cubit
          ..toggleBank()
          ..setMode(InteractionMode.mute);
        expect(await bank(), 1);
        cubit
          ..toggleBank()
          ..setMode(InteractionMode.record);
        expect(await bank(), 0);
      });

      test('no emission shows a mode on the bank of another mode', () async {
        cubit
          ..setMode(InteractionMode.custom)
          ..toggleBank();
        final seen = <(InteractionMode, int)>[];
        final sub = cubit.stream.listen(
          (state) => seen.add((state.mode, state.activeBank)),
        );
        cubit
          ..setMode(InteractionMode.record)
          ..setMode(InteractionMode.custom)
          ..setMode(InteractionMode.fade);
        await pumpEventQueue();
        await sub.cancel();
        expect(seen.toSet(), {
          (InteractionMode.record, 0),
          (InteractionMode.custom, 1),
          (InteractionMode.fade, 0),
        });
      });

      for (final mode in [
        InteractionMode.fade,
        InteractionMode.reverse,
        InteractionMode.peel,
        InteractionMode.multiply,
        InteractionMode.divide,
        InteractionMode.fx,
      ]) {
        test('${mode.name} opened from Custom B shows the track bank, and '
            'its page is dropped on leaving', () async {
          cubit
            ..setMode(InteractionMode.custom)
            ..toggleBank()
            ..setMode(mode);
          expect(await bank(), 0);
          cubit.toggleBank();
          expect(await bank(), 1);
          cubit.setMode(InteractionMode.record);
          expect(await bank(), 0);
        });
      }

      test('FX and Sessions opened from Custom B go back to it', () async {
        cubit
          ..setMode(InteractionMode.custom)
          ..toggleBank()
          ..setMode(InteractionMode.fx);
        expect(await bank(), 0);
        cubit.activateFootFxPedal(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.custom);
        expect(await bank(), 1);

        cubit
          ..setMode(InteractionMode.sessions)
          ..activateFootSessionsPedal(PedalButton.mode);
        expect(cubit.state.mode, InteractionMode.custom);
        expect(await bank(), 1);
      });

      test('a refused entry into FX moves no bank', () async {
        cubit
          ..setMode(InteractionMode.custom)
          ..toggleBank();
        final before = cubit.state;
        when(() => looper.cancelArm(channel: any(named: 'channel')))
            .thenReturn(EngineResult.invalid);
        cubit.setMode(InteractionMode.fx);
        expect(cubit.state.mode, InteractionMode.custom);
        expect(await bank(), 1);
        expect(cubit.state.trackBank, before.trackBank);
        expect(cubit.state.customBank, before.customBank);
      });

      test('Clear all from Custom B shows the track bank', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit
          ..setMode(InteractionMode.custom)
          ..toggleBank()
          ..clearAll();
        expect(cubit.state.mode, InteractionMode.record);
        expect(await bank(), 0);
        expect(cubit.state.customBank, 1);
      });

      test(
        'a track selected in Multiply is on its bank after leaving',
        () async {
          cubit
            ..setMode(InteractionMode.multiply)
            ..selectTrack(5);
          expect(await bank(), 1);
          cubit.setMode(InteractionMode.record);
          expect(cubit.state.cursor, 5);
          expect(await bank(), 1);
        },
      );

      test('a track selected in Custom does not turn its page', () async {
        cubit
          ..setMode(InteractionMode.custom)
          ..selectTrack(5);
        expect(cubit.state.cursor, 5);
        expect(await bank(), 0);
        expect(cubit.state.trackBank, 0);
      });

      test('a shrinking track list clamps the track bank in every mode and '
          'leaves the Custom page', () async {
        cubit
          ..selectTrack(7)
          ..setMode(InteractionMode.custom)
          ..toggleBank();
        setEngine(_emptyTracks(4));
        expect(cubit.state.cursor, 3);
        expect(cubit.state.trackBank, 0);
        expect(cubit.state.activeBank, 1);
      });
    });

    group('recPlay in Rec mode', () {
      test('drives the cursor track record cycle', () {
        cubit.recPlay();
        verify(() => looper.record()).called(1);
      });

      test('a foot Record press survives a single refusal', () async {
        // #1146: the engine refuses a fresh capture for one callback block
        // after an emptying; the repository owes the press one retry, so the
        // contact stays accepted (lit) while it resolves.
        when(() => looper.record(channel: any(named: 'channel')))
            .thenReturn(EngineResult.notReady);
        when(() => looper.recordRetryPending(0)).thenReturn(true);

        transport.press(PedalButton.recPlay, down: true);
        await pumpEventQueue();
        verify(() => looper.record(channel: any(named: 'channel'))).called(1);
        expect(transport.lastFrame?.isOn(PedalButton.recPlay), isTrue);
        transport.press(PedalButton.recPlay, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame?.isOn(PedalButton.recPlay), isFalse);
      });

      test(
        'a refused Record press with no retry owed lights only while held',
        () async {
          when(() => looper.record(channel: any(named: 'channel')))
              .thenReturn(EngineResult.notReady);

          transport.press(PedalButton.recPlay, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.recPlay), isTrue);
          transport.press(PedalButton.recPlay, down: false);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.recPlay), isFalse);
        },
      );

      test('unmutes a muted, still-running track without recording, and a '
          'second press overdubs', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, muted: true, lengthFrames: 48000),
          ]),
        );
        cubit.recPlay();
        verify(() => looper.setMute(muted: false)).called(1);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        verifyNever(() => looper.play(channel: any(named: 'channel')));

        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit.recPlay();
        verify(() => looper.record()).called(1);
      });

      test('unmuting a running track calls off its queued overdub', () {
        setEngine(
          _tracksWith(const [
            Track(
              state: TrackState.playing,
              muted: true,
              pending: true,
              lengthFrames: 48000,
            ),
          ]),
        );
        cubit.recPlay();
        verify(() => looper.setMute(muted: false)).called(1);
        // The stop ends a pass the arm started since the last poll.
        verifyInOrder([
          () => looper.cancelArm(channel: 0),
          () => looper.stopRecordControl(channel: 0),
        ]);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
      });

      test('a press on a muted empty track unmutes it and records', () {
        setEngine(_tracksWith(const [Track(muted: true)]));
        cubit.recPlay();
        verify(() => looper.setMute(muted: false)).called(1);
        verify(() => looper.record()).called(1);
      });

      // A capturing track is never muted (`capturing-never-muted`).
      for (final capturing in [TrackState.recording, TrackState.overdubbing]) {
        test('a press while ${capturing.name} closes the pass', () {
          setEngine(
            _tracksWith([Track(state: capturing, lengthFrames: 48000)]),
          );
          cubit.recPlay();
          verify(() => looper.record()).called(1);
        });
      }

      test('resumes a muted, parked track without overdub', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, muted: true, lengthFrames: 48000),
          ]),
        );
        cubit.recPlay();
        verify(() => looper.setMute(muted: false)).called(1);
        verify(() => looper.play()).called(1);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
      });

      test('takeLocked suppresses recPlay', () {
        final ownedFade = testFadeSettings();
        final locked = ControlCubit(
          sessions: SessionControls(),
          log: silentLog,
          fxPersistence: FxChainPersistence(looper: looper),
          looper: looper,
          mixSettings: testMixSettings(looper),
          pedal: pedal,
          settings: settings,
          performance: performance,
          takeLocked: () => true,
          fadeSettings: ownedFade,
          ownedValues: OwnedValuePort(
            looper: looper,
            clickVolume: FakeClickVolumeControl(),
            clickMode: FakeClickModeControl(),
            recordStart: FakeRecordStartControl(),
            decay: FakeDecayControl(),
            oneShot: FakeOneShotControl(),
            recordLength: FakeRecordLengthControl(),
            recordTiming: FakeRecordTimingControl(),
            fade: ownedFade,
          ),
          tunerSettings: TunerSettings(settings: settings),
        );
        addTearDown(locked.close);
        locked.recPlay();
        verifyNever(() => looper.record());
      });

      test('takeLocked suppresses rec-mode trackPressed', () {
        final ownedFade = testFadeSettings();
        final locked = ControlCubit(
          sessions: SessionControls(),
          log: silentLog,
          fxPersistence: FxChainPersistence(looper: looper),
          looper: looper,
          mixSettings: testMixSettings(looper),
          pedal: pedal,
          settings: settings,
          performance: performance,
          takeLocked: () => true,
          fadeSettings: ownedFade,
          ownedValues: OwnedValuePort(
            looper: looper,
            clickVolume: FakeClickVolumeControl(),
            clickMode: FakeClickModeControl(),
            recordStart: FakeRecordStartControl(),
            decay: FakeDecayControl(),
            oneShot: FakeOneShotControl(),
            recordLength: FakeRecordLengthControl(),
            recordTiming: FakeRecordTimingControl(),
            fade: ownedFade,
          ),
          tunerSettings: TunerSettings(settings: settings),
        );
        addTearDown(locked.close);
        locked.trackPressed(2);
        expect(locked.state.cursor, 0);
      });

      test('takeLocked suppresses togglePerformanceRecord', () async {
        final ownedFade = testFadeSettings();
        final locked = ControlCubit(
          sessions: SessionControls(),
          log: silentLog,
          fxPersistence: FxChainPersistence(looper: looper),
          looper: looper,
          mixSettings: testMixSettings(looper),
          pedal: pedal,
          settings: settings,
          performance: performance,
          takeLocked: () => true,
          fadeSettings: ownedFade,
          ownedValues: OwnedValuePort(
            looper: looper,
            clickVolume: FakeClickVolumeControl(),
            clickMode: FakeClickModeControl(),
            recordStart: FakeRecordStartControl(),
            decay: FakeDecayControl(),
            oneShot: FakeOneShotControl(),
            recordLength: FakeRecordLengthControl(),
            recordTiming: FakeRecordTimingControl(),
            fade: ownedFade,
          ),
          tunerSettings: TunerSettings(settings: settings),
        );
        addTearDown(locked.close);
        locked.togglePerformanceRecord();
        expect(locked.state.performanceToggleRequest, 0);
      });

      test('takeLocked suppresses pedal Clear', () async {
        final lockedTransport = FakePedalLink();
        final lockedPedal = PedalRepository(lockedTransport);
        lockedTransport.hello();
        await pumpEventQueue();
        addTearDown(lockedPedal.dispose);
        final ownedFade = testFadeSettings();
        final locked = ControlCubit(
          sessions: SessionControls(),
          log: silentLog,
          fxPersistence: FxChainPersistence(looper: looper),
          looper: looper,
          mixSettings: testMixSettings(looper),
          pedal: lockedPedal,
          settings: settings,
          performance: performance,
          takeLocked: () => true,
          fadeSettings: ownedFade,
          ownedValues: OwnedValuePort(
            looper: looper,
            clickVolume: FakeClickVolumeControl(),
            clickMode: FakeClickModeControl(),
            recordStart: FakeRecordStartControl(),
            decay: FakeDecayControl(),
            oneShot: FakeOneShotControl(),
            recordLength: FakeRecordLengthControl(),
            recordTiming: FakeRecordTimingControl(),
            fade: ownedFade,
          ),
          tunerSettings: TunerSettings(settings: settings),
        );
        addTearDown(locked.close);
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        lockedTransport.press(PedalButton.clear, down: true);
        await Future<void>.delayed(Duration.zero);
        verifyNever(() => looper.clear());
        verifyNever(() => looper.clear(channel: any(named: 'channel')));
      });
    });

    group('recPlay in Mute mode', () {
      test('parked: resumes the latched set and consumes it', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode() // -> mute, parkedResume = {0, 1}
          ..recPlay();
        verify(() => looper.play()).called(1);
        verify(() => looper.play(channel: 1)).called(1);
        verifyNever(() => looper.play(channel: 2));
        // A deferred launch (count-in, quantized) leaves the loop parked, so
        // the membership is kept until the loop is observed running.
        expect(cubit.state.parkedResume, {0, 1});
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        expect(cubit.state.parkedResume, isEmpty); // consumed
      });

      test('a running snapshot before Stop lands keeps the latched set', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode() // Mute while running
          ..stop(); // latches the running set
        expect(cubit.state.parkedResume, {0, 1});
        // A poll lands before the engine applies the stops: still running.
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        expect(cubit.state.parkedResume, {0, 1});
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        expect(cubit.state.parkedResume, {
          0,
          1,
        }, reason: 'parked with the latch');
      });

      // #1957: a deselected track comes back from a parked Rec/Play running
      // but muted (the engine resumes everything). The next Stop must not
      // save it: its parked LED is dark, so Rec/Play must leave it out, and a
      // press on it must bring it in, not take it out.
      group('a muted running track (#1957)', () {
        const playing = [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          Track(
            channel: 3,
            state: TrackState.playing,
            lengthFrames: 48000,
            muted: true,
          ),
        ];
        const parked = [
          Track(state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          Track(
            channel: 3,
            state: TrackState.stopped,
            lengthFrames: 48000,
            muted: true,
          ),
        ];

        test('is not saved by Stop, and Rec/Play leaves it muted', () {
          setEngine(_tracksWith(playing));
          cubit
            ..toggleMode() // Mute while running
            ..stop();
          expect(cubit.state.parkedResume, {0, 1});
          verify(() => looper.stopTrack(channel: 3)).called(1);
          setEngine(_tracksWith(parked));
          cubit.recPlay();
          verify(() => looper.play()).called(1);
          verify(() => looper.play(channel: 1)).called(1);
          verifyNever(() => looper.setMute(muted: false, channel: 3));
        });

        test('a press on it while parked brings it back', () {
          setEngine(_tracksWith(playing));
          cubit
            ..toggleMode()
            ..stop();
          setEngine(_tracksWith(parked));
          cubit.trackPressed(3);
          expect(cubit.state.parkedResume, {0, 1, 3});
          verify(() => looper.setMute(muted: false, channel: 3)).called(1);
        });

        test('marks changed while stopped: a new rhythm track resumes with '
            'the others, and one section stays (SEG-203)', () {
          void band(TrackState state, Set<int> rhythm) {
            final rig = LooperState(
              tracks: [
                for (var i = 0; i < 4; i++)
                  Track(
                    channel: i,
                    state: i < 2 ? state : TrackState.stopped,
                    lengthFrames: 48000,
                  ),
              ],
              transport: TransportState(
                looperMode: LooperMode.band,
                rhythmTracks: rhythm,
              ),
            );
            when(() => looper.state).thenReturn(rig);
            looperStates.add(rig);
          }

          band(TrackState.playing, {0});
          cubit
            ..toggleMode()
            ..stop();
          expect(cubit.state.parkedResume, {0, 1});
          band(TrackState.stopped, {0});
          band(TrackState.stopped, {0, 2});
          expect(cubit.state.parkedResume, {0, 1, 2});
          band(TrackState.stopped, {2});
          expect(cubit.state.parkedResume.where((c) => c != 2), hasLength(1));
          expect(cubit.state.parkedResume, contains(2));

          // Marked from another mode, it is in the set Mute comes back with.
          cubit.setMode(InteractionMode.peel);
          band(TrackState.stopped, {2, 3});
          cubit.setMode(InteractionMode.mute);
          expect(cubit.state.parkedResume, containsAll(<int>{2, 3}));
          expect(cubit.state.parkedResume, hasLength(3));
        });

        test('a mute no poll has shown yet keeps the track out', () {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          when(() => looper.trackMuted(1)).thenReturn(true);
          cubit
            ..toggleMode()
            ..stop();
          expect(cubit.state.parkedResume, {0});
        });

        test('Stop with nothing audible saves nothing: Rec/Play brings back '
            'every take', () {
          setEngine(
            _tracksWith(const [
              Track(
                state: TrackState.playing,
                lengthFrames: 48000,
                muted: true,
              ),
            ]),
          );
          cubit
            ..toggleMode()
            ..stop();
          expect(cubit.state.parkedResume, isEmpty);
        });
      });

      test('a second Rec/Play during a deferred launch keeps the deselected '
          'member out', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode() // parkedResume = {0, 1}
          ..trackPressed(1); // deselect track 2 while parked
        expect(cubit.state.parkedResume, {0});
        cubit
          ..recPlay() // deferred: the loop stays parked
          ..recPlay(); // toggles the same member, cancelling the launch
        verify(() => looper.play()).called(2);
        verifyNever(() => looper.play(channel: 1));
        verifyNever(() => looper.setMute(muted: false, channel: 1));
        expect(cubit.state.parkedResume, {0});
      });

      test('parked with an empty resume set falls back to ALL content', () {
        // Enter Play with nothing recorded: the latch is empty. Content
        // appearing afterwards (e.g. a session load while parked) never
        // re-latches — the reducer only prunes — so Rec/Play falls back.
        cubit.toggleMode();
        expect(cubit.state.parkedResume, isEmpty);
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit.recPlay();
        verify(() => looper.play()).called(1);
        verify(() => looper.play(channel: 1)).called(1);
      });

      test('refused deselected mute prevents parked transport resume', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode()
          ..trackPressed(1);
        expect(cubit.state.parkedResume, {0});
        when(() => looper.setMute(muted: true, channel: 1))
            .thenReturn(EngineResult.invalid);
        cubit.recPlay();
        verifyNever(() => looper.play(channel: any(named: 'channel')));
        expect(cubit.state.parkedResume, {0});
      });

      for (final parked in [true, false]) {
        test(
          'later mute refusal prevents every play (parked: $parked)',
          () async {
            setEngine(
              _tracksWith([
                Track(
                  state: parked ? TrackState.stopped : TrackState.playing,
                  lengthFrames: 48000,
                ),
                const Track(
                  channel: 1,
                  state: TrackState.stopped,
                  muted: true,
                  lengthFrames: 48000,
                ),
                const Track(
                  channel: 2,
                  state: TrackState.stopped,
                  lengthFrames: 48000,
                ),
              ]),
            );
            cubit.toggleMode();
            final before = cubit.state.parkedResume;
            when(() => looper.setMute(muted: false, channel: 1))
                .thenReturn(EngineResult.invalid);
            cubit.recPlay();
            verifyNever(() => looper.play(channel: any(named: 'channel')));
            verify(() => looper.setMute(muted: false, channel: 2)).called(1);
            expect(cubit.state.parkedResume, before);
            await pumpEventQueue();
            expect(await settings.loadLaneMute(0, 0), isFalse);
            when(() => looper.setMute(muted: false, channel: 1))
                .thenReturn(EngineResult.ok);
            cubit.recPlay();
            for (var channel = 0; channel < 3; channel++) {
              verify(() => looper.play(channel: channel)).called(1);
            }
            // Kept until a snapshot shows the loop running.
            expect(cubit.state.parkedResume, before);
          },
        );
      }

      test('nothing recorded: a no-op', () {
        cubit
          ..toggleMode()
          ..recPlay();
        verifyNever(() => looper.play(channel: any(named: 'channel')));
      });

      test('running: expands to the whole content set', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode()
          ..recPlay();
        // ch1 (parked content) joins; ch0 is re-asserted too.
        verify(() => looper.play()).called(1);
        verify(() => looper.play(channel: 1)).called(1);
      });

      test('running with the full audible set already in: a no-op', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode()
          ..recPlay();
        verifyNever(() => looper.play(channel: any(named: 'channel')));
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
      });
    });

    // What is heard after it, in every looper mode, is
    // resume_all_native_test.dart.
    group('resumeAll', () {
      const stopped = [
        Track(
          state: TrackState.stopped,
          muted: true,
          lengthFrames: 48000,
          lanes: [Lane(muted: true, mutedByStop: true), Lane(muted: true)],
        ),
        Track(
          channel: 1,
          state: TrackState.stopped,
          muted: true,
          lengthFrames: 48000,
          lanes: [Lane(muted: true)],
        ),
      ];

      setUp(() {
        when(
          () => looper.setLaneMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            lane: any(named: 'lane'),
          ),
        ).thenReturn(EngineResult.ok);
      });

      test('unmutes only the lanes a Stop muted, then plays every take', () {
        when(() => looper.laneCount(0)).thenReturn(2);
        setEngine(_tracksWith(stopped));
        cubit.resumeAll();
        verifyInOrder([
          () => looper.setLaneMute(muted: false, channel: 0, lane: 0),
          () => looper.play(),
          () => looper.play(channel: 1),
        ]);
        verifyNever(
          () => looper.setLaneMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            lane: any(named: 'lane'),
          ),
        );
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
          ),
        );
      });

      test('starts nothing when a mute it must take back is refused', () {
        setEngine(_tracksWith(stopped));
        when(() => looper.setLaneMute(muted: false, channel: 0, lane: 0))
            .thenReturn(EngineResult.notReady);
        cubit.resumeAll();
        verifyNever(() => looper.play(channel: any(named: 'channel')));
      });

      test('works whatever mode and track the console is on', () {
        setEngine(_tracksWith(stopped));
        cubit
          ..selectTrack(5)
          ..setMode(InteractionMode.custom)
          ..resumeAll();
        verify(() => looper.play()).called(1);
        verify(() => looper.play(channel: 1)).called(1);
        expect(cubit.state.cursor, 5);
        expect(cubit.state.mode, InteractionMode.custom);
      });

      test('leaves a take being recorded beside stopped tracks alone', () {
        setEngine(
          _tracksWith([
            ...stopped,
            const Track(
              channel: 2,
              state: TrackState.recording,
              lengthFrames: 512,
            ),
          ]),
          looperMode: LooperMode.free,
        );
        cubit.resumeAll();
        verify(() => looper.play(channel: 1)).called(1);
        verifyNever(() => looper.play(channel: 2));
      });
    });

    group('stop', () {
      test(
        'Rec Stop cancels before snapshot publication without toggling record',
        () {
          cubit.stop();
          verifyInOrder([
            () => looper.stopRecordControl(channel: 0),
            () => looper.setMute(muted: true, byStop: true),
          ]);
          verifyNever(() => looper.record(channel: any(named: 'channel')));
        },
      );

      test('refused Rec Stop leaves mute and playback unchanged', () {
        when(() => looper.stopRecordControl(channel: 0))
            .thenReturn(EngineResult.notReady);
        cubit.stop();
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        );
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        verifyNever(() => looper.record(channel: any(named: 'channel')));
      });

      test(
        'Mute Stop cancels an unpublished countdown without touching grid arms',
        () {
          cubit
            ..setMode(InteractionMode.mute)
            ..stop();
          verify(() => looper.cancelCountIn()).called(1);
          verifyNever(() => looper.cancelArm(channel: any(named: 'channel')));
          verifyNever(() => looper.record(channel: any(named: 'channel')));
        },
      );

      test(
        'refused Count-in cancellation leaves Mute Stop and resume intact',
        () {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          cubit.setMode(InteractionMode.mute);
          final resume = cubit.state.parkedResume;
          when(() => looper.cancelCountIn()).thenReturn(EngineResult.invalid);
          cubit.stop();
          expect(cubit.state.parkedResume, resume);
          verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        },
      );

      test('Rec mode: mutes the cursor track', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit.stop();
        verify(() => looper.setMute(muted: true, byStop: true)).called(1);
        // It keeps playing, so its mute gates its tail (#1773).
        verifyNever(
          () => looper.spareTail(
            channel: any(named: 'channel'),
            following: any(named: 'following'),
          ),
        );
        // ch1 keeps sounding: no park.
        verifyNever(
          () => looper.stopRecordPark(
            channel: any(named: 'channel'),
            following: any(named: 'following'),
          ),
        );
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
      });

      test('Rec mode: finalizes a capture before muting', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        cubit.stop();
        verify(() => looper.stopRecordControl(channel: 0)).called(1);
        verify(() => looper.setMute(muted: true, byStop: true)).called(1);
      });

      // Records what ControlCubit.stop sends, in order.
      List<String> recordSent() {
        final sent = <String>[];
        when(
          () => looper.stopRecordPark(
            channel: any(named: 'channel'),
            following: any(named: 'following'),
          ),
        ).thenAnswer((i) {
          sent.add(
            'park ${i.namedArguments[#channel]} '
            '${i.namedArguments[#following]}',
          );
          return EngineResult.ok;
        });
        when(() => looper.stopRecordControl(channel: any(named: 'channel')))
            .thenAnswer((i) {
              sent.add('stopRecordControl ${i.namedArguments[#channel]}');
              return EngineResult.ok;
            });
        when(
          () => looper.spareTail(
            channel: any(named: 'channel'),
            following: any(named: 'following'),
          ),
        ).thenAnswer((i) {
          sent.add('spare ${i.namedArguments[#channel]}');
          return EngineResult.ok;
        });
        when(() => looper.stopTrack(channel: any(named: 'channel')))
            .thenAnswer((i) {
              sent.add('stop ${i.namedArguments[#channel]}');
              return EngineResult.ok;
            });
        when(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        ).thenAnswer((i) {
          sent.add(
            'mute ${i.namedArguments[#channel]} '
            '${i.namedArguments[#muted]}',
          );
          return EngineResult.ok;
        });
        return sent;
      }

      test('Rec mode: muting the sole audible track parks everything, and '
          'the mute after the park spares its Post tails (#1773, #1782)', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        final sent = recordSent();
        cubit.stop();
        // The engine parks; the park reserves room for the 1 lane mute.
        expect(sent, ['park 0 1', 'mute 0 true']);
      });

      test('Rec mode: Stop on the sole loop while it overdubs ends the '
          'overdub and parks in the engine, then mutes (#1782)', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
          ]),
        );
        final sent = recordSent();
        cubit.stop();
        // One command does the finish and the park, at the press or at the
        // grid end the engine arms; nothing here stops a track early.
        expect(sent, ['park 0 1', 'mute 0 true']);
      });

      test('Rec mode: a second Stop during the armed wait sends the park '
          'again, never a stop that would cut the pass (#1782)', () {
        // The engine keeps the armed end, so the track still overdubs.
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
          ]),
        );
        final sent = recordSent();
        cubit
          ..stop()
          ..stop();
        expect(sent, ['park 0 1', 'mute 0 true', 'park 0 1', 'mute 0 true']);
      });

      test('Rec mode: Stop while overdubbing beside another playing loop '
          'finishes and mutes without a park (#1782)', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        final sent = recordSent();
        cubit.stop();
        expect(sent, ['stopRecordControl 0', 'mute 0 true']);
      });

      test('Rec mode: a full command ring refuses the whole sole-loop Stop: '
          'no mute (#1773, #1782)', () {
        for (final state in [TrackState.playing, TrackState.overdubbing]) {
          setEngine(_tracksWith([Track(state: state, lengthFrames: 48000)]));
          when(
            () => looper.stopRecordPark(
              channel: any(named: 'channel'),
              following: any(named: 'following'),
            ),
          ).thenReturn(EngineResult.notReady);
          cubit.stop();
          verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
          verifyNever(
            () => looper.setMute(
              muted: any(named: 'muted'),
              channel: any(named: 'channel'),
              byStop: any(named: 'byStop'),
            ),
          );
        }
      });

      test('Rec mode: Stop on a stopped track spares its tail, with no '
          'stops (#1773)', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit.stop();
        // Room for the one lane mute; nothing to stop.
        verify(() => looper.spareTail(following: 1)).called(1);
        verify(() => looper.setMute(muted: true, byStop: true)).called(1);
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        verifyNever(
          () => looper.stopRecordPark(
            channel: any(named: 'channel'),
            following: any(named: 'following'),
          ),
        );
      });

      test(
        'Mute mode: parks every running track and latches the resume set',
        () {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
              Track(
                channel: 1,
                state: TrackState.playing,
                muted: true,
                lengthFrames: 48000,
              ),
            ]),
          );
          cubit
            ..toggleMode()
            ..stop();
          // Muted-but-running ch1 is frozen too (mute silences, park
          // freezes).
          verify(() => looper.stopTrack()).called(1);
          verify(() => looper.stopTrack(channel: 1)).called(1);
          // The latch captured the heard running set at INTENT time: the
          // muted track's parked LED is dark, so Rec/Play leaves it out
          // (#1957).
          expect(cubit.state.parkedResume, {0});
        },
      );

      test('Mute mode: stop while already parked keeps the resume set', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode() // parkedResume = {0}
          ..stop();
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        expect(cubit.state.parkedResume, {0});
      });
    });

    group('trackPressed in Rec mode', () {
      test('selects the track while idle', () {
        cubit.trackPressed(2);
        expect(cubit.state.cursor, 2);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
      });

      test('finishes the loop when the capturing track is pressed', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        cubit.trackPressed(0);
        verify(() => looper.record()).called(1);
      });

      test('hands off a live recording to the pressed track', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        cubit.trackPressed(2);
        verify(() => looper.record(resume: false)).called(1); // finalize
        verify(() => looper.record(channel: 2)).called(1); // start pressed
        expect(cubit.state.cursor, 2);
      });
    });

    group('trackPressed in Mute mode', () {
      test('an empty track is a no-op', () {
        cubit
          ..toggleMode()
          ..trackPressed(3);
        verifyNever(() => looper.play(channel: any(named: 'channel')));
        expect(cubit.state.parkedResume, isEmpty);
      });

      test('parked: toggles resume membership, unmuting a joining track', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              muted: true,
              lengthFrames: 48000,
            ),
          ]),
        );
        cubit
          ..toggleMode() // parkedResume = {0, 1}
          ..trackPressed(0); // leave the set
        expect(cubit.state.parkedResume, {1});
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));

        cubit.trackPressed(0); // rejoin
        expect(cubit.state.parkedResume, {0, 1});

        // A muted member leaving then rejoining: the rejoin is a muted
        // NON-member arming, so it unmutes to read green.
        cubit.trackPressed(1); // leave -> {0}
        expect(cubit.state.parkedResume, {0});
        cubit.trackPressed(1); // rejoin: muted non-member -> unmute
        verify(() => looper.setMute(muted: false, channel: 1)).called(1);
        expect(cubit.state.parkedResume, {0, 1});
      });

      test('running mute persists the accepted lane value', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode()
          ..trackPressed(0);
        await pumpEventQueue();
        expect(await settings.loadLaneMute(0, 0), isTrue);
      });

      test('refused last-track mute cannot park the transport', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        when(() => looper.setMute(muted: true))
            .thenReturn(EngineResult.invalid);
        cubit
          ..toggleMode()
          ..trackPressed(0);
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
      });

      test(
        'refused parked unmute cannot play or consume resume membership',
        () {
          setEngine(
            _tracksWith(const [
              Track(
                state: TrackState.stopped,
                muted: true,
                lengthFrames: 48000,
              ),
            ]),
          );
          when(() => looper.setMute(muted: false))
              .thenReturn(EngineResult.invalid);
          cubit.toggleMode();
          final before = cubit.state.parkedResume;
          cubit.recPlay();
          verifyNever(() => looper.play(channel: any(named: 'channel')));
          expect(cubit.state.parkedResume, before);
        },
      );

      test('running: a live track press toggles its mute', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode()
          ..trackPressed(0);
        verify(() => looper.setMute(muted: true)).called(1);
        // ch1 keeps sounding: no park.
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));

        // Engine reflects the mute; pressing again unmutes (out-of-mix join).
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, muted: true, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit.trackPressed(0);
        verify(() => looper.setMute(muted: false)).called(1);
      });

      test('muting the last audible track parks with an empty latch', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, muted: true, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        cubit
          ..toggleMode()
          ..trackPressed(1); // mute the only audible track
        verify(() => looper.setMute(muted: true, channel: 1)).called(1);
        // Every running track parks (the muted one too).
        verify(() => looper.stopTrack()).called(1);
        verify(() => looper.stopTrack(channel: 1)).called(1);
        // Empty latch: the next Rec/Play falls back to ALL content.
        expect(cubit.state.parkedResume, isEmpty);
      });

      test('running: a parked content track joins the mix', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              muted: true,
              lengthFrames: 48000,
            ),
          ]),
        );
        cubit
          ..toggleMode()
          ..trackPressed(1);
        verify(() => looper.setMute(muted: false, channel: 1)).called(1);
        verify(() => looper.play(channel: 1)).called(1);
      });
    });

    group('Song and Band sections (#1077, #1323)', () {
      final sections = _tracksWith(const [
        Track(state: TrackState.playing, lengthFrames: 48000),
        Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
        Track(channel: 5, state: TrackState.stopped, lengthFrames: 48000),
      ]);

      test('a Record-mode press on a stopped section selects it and asks for '
          'it; the engine queues, cancels and replaces', () {
        setEngine(sections, looperMode: LooperMode.song);
        cubit.trackPressed(1);
        expect(cubit.state.cursor, 1);
        verify(() => looper.play(channel: 1)).called(1);
        setEngine(sections, looperMode: LooperMode.song, songQueuedTrack: 1);
        cubit.trackPressed(1); // a press on the waiting section cancels it
        verify(() => looper.cancelArm(channel: 1)).called(1);
        verifyNever(() => looper.play(channel: 1));
        cubit.trackPressed(5); // the engine replaces the request
        expect(cubit.state.cursor, 5);
        verify(() => looper.play(channel: 5)).called(1);
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        );
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
      });

      test('a press on the waiting section while another captures cancels '
          'the request and leaves the capture running', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
          songQueuedTrack: 1,
        );
        cubit.trackPressed(1);
        expect(cubit.state.cursor, 1);
        verify(() => looper.cancelArm(channel: 1)).called(1);
        verifyNever(() => looper.record(channel: any(named: 'channel')));
        verifyNever(() => looper.record());
      });

      test('a press on the sounding or an empty section only selects it', () {
        setEngine(sections, looperMode: LooperMode.song);
        cubit.trackPressed(0);
        expect(cubit.state.cursor, 0);
        cubit.trackPressed(2);
        expect(cubit.state.cursor, 2);
        verifyNever(() => looper.play(channel: any(named: 'channel')));
        verifyNever(() => looper.cancelArm(channel: any(named: 'channel')));
      });

      test('a press on a muted stopped section unmutes it before asking for '
          'it', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 48000,
              muted: true,
            ),
          ]),
          looperMode: LooperMode.song,
        );
        cubit.trackPressed(1);
        verifyInOrder([
          () => looper.setMute(muted: false, channel: 1),
          () => looper.play(channel: 1),
        ]);
      });

      test('Rec/Play on the selected stopped or empty section is a Record '
          'the engine holds for the sounding section', () {
        setEngine(sections, looperMode: LooperMode.song);
        cubit
          ..selectTrack(1)
          ..recPlay();
        verify(() => looper.record(channel: 1)).called(1);
        cubit
          ..selectTrack(2)
          ..recPlay();
        verify(() => looper.record(channel: 2)).called(1);
        verifyNever(() => looper.play(channel: any(named: 'channel')));
      });

      test('in Band the primary only selects and a section switches', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.band,
          primaryTrack: 0,
        );
        cubit.trackPressed(0);
        expect(cubit.state.cursor, 0);
        verifyNever(() => looper.play());
        cubit.trackPressed(2);
        verify(() => looper.play(channel: 2)).called(1);
      });

      test('Band Mute-mode Rec/Play starts the primary and one section', () {
        final band = _tracksWith(const [
          Track(state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
        ]);
        setEngine(band, looperMode: LooperMode.band, primaryTrack: 0);
        cubit
          ..setMode(InteractionMode.mute)
          ..recPlay();
        verify(() => looper.play()).called(1);
        verify(() => looper.play(channel: 1)).called(1);
        verifyNever(() => looper.play(channel: 2));
        // The section left stopped keeps its mute: it does not unpark.
        verifyNever(() => looper.setMute(muted: true, channel: 2));
        // Running, the expansion keeps the sounding section, not another.
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.band,
          primaryTrack: 0,
        );
        cubit.recPlay();
        verifyNever(() => looper.play(channel: 1));
        // A muted primary comes back, and the sounding section gets no Play:
        // the engine would read it as a cancel of the waiting section.
        clearInteractions(looper);
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000, muted: true),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.band,
          primaryTrack: 0,
          songQueuedTrack: 1,
        );
        cubit.recPlay();
        verify(() => looper.setMute(muted: false)).called(1);
        verifyNever(() => looper.play(channel: 1));
        verifyNever(() => looper.play(channel: 2));
      });

      test(
        'Rec/Play on a muted section that already waits only unmutes it',
        () {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
              Track(
                channel: 1,
                state: TrackState.stopped,
                lengthFrames: 48000,
                muted: true,
              ),
            ]),
            looperMode: LooperMode.song,
            songQueuedTrack: 1,
          );
          cubit
            ..selectTrack(1)
            ..recPlay();
          verify(() => looper.setMute(muted: false, channel: 1)).called(1);
          verifyNever(() => looper.play(channel: 1));
        },
      );

      test("Song's Mute mode leaves a capturing section's pass alone", () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..trackPressed(0);
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        );
      });

      test('a muted section keeps its mute when the engine would refuse its '
          'request', () {
        // Section 0 sounds first; section 2, beside it, captures.
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 48000,
              muted: true,
            ),
            Track(channel: 2, state: TrackState.recording),
          ]),
          looperMode: LooperMode.song,
        );
        cubit.selectTrack(1);
        clearInteractions(looper);
        cubit.recPlay();
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        );
        verifyNever(() => looper.play(channel: 1));
      });

      test("Band's Mute mode cancels the waiting section with a press, and "
          'enters with one section in the resume set', () {
        final band = _tracksWith(const [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 2),
          Track(channel: 3, state: TrackState.stopped, lengthFrames: 48000),
        ]);
        setEngine(
          band,
          looperMode: LooperMode.band,
          primaryTrack: 0,
          songQueuedTrack: 2,
          songQueueRecord: true,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..trackPressed(2); // an empty section waiting to record
        verify(() => looper.cancelArm(channel: 2)).called(1);
        expect(cubit.state.parkedResume, isNot(contains(3)));
        expect(cubit.state.parkedResume, containsAll(<int>[0, 1]));
      });

      test("Band's Mute mode only unmutes a muted section that runs", () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 48000,
              muted: true,
            ),
            Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.band,
          primaryTrack: 0,
          songQueuedTrack: 2,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..trackPressed(1);
        verify(() => looper.setMute(muted: false, channel: 1)).called(1);
        verifyNever(() => looper.play(channel: 1));
      });

      test('Record-mode Stop on the waiting section calls its request off', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1),
          ]),
          looperMode: LooperMode.song,
          songQueuedTrack: 1,
          songQueueRecord: true,
        );
        cubit
          ..selectTrack(1)
          ..stop();
        verify(() => looper.cancelArm(channel: 1)).called(1);
        verifyNever(
          () => looper.setMute(
            muted: any(named: 'muted'),
            channel: any(named: 'channel'),
            byStop: any(named: 'byStop'),
          ),
        );
      });

      test('Stop drops an empty section waiting to record', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1),
          ]),
          looperMode: LooperMode.song,
          songQueuedTrack: 1,
          songQueueRecord: true,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..stop();
        verify(() => looper.stopTrack()).called(1);
        // The engine's Stop on the waiting section drops the request and
        // its arm, or stops the take if the handoff started it.
        verify(() => looper.stopTrack(channel: 1)).called(1);
      });

      test("Band's Stop stops the section waiting to start", () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.band,
          primaryTrack: 0,
          songQueuedTrack: 2,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..stop();
        verify(() => looper.stopTrack()).called(1);
        verify(() => looper.stopTrack(channel: 1)).called(1);
        verify(() => looper.stopTrack(channel: 2)).called(1);
      });

      test('parked Band keeps one section in the resume set', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.band,
          primaryTrack: 0,
        );
        cubit.setMode(InteractionMode.mute);
        final primary = cubit.state.parkedResume.contains(0);
        // Take section 1 out if it is in, then add it.
        if (cubit.state.parkedResume.contains(1)) cubit.trackPressed(1);
        cubit.trackPressed(1);
        expect(cubit.state.parkedResume, contains(1));
        expect(cubit.state.parkedResume, isNot(contains(2)));
        cubit.trackPressed(2); // replaces section 1
        expect(cubit.state.parkedResume, contains(2));
        expect(cubit.state.parkedResume, isNot(contains(1)));
        // The primary is no section: its membership is untouched.
        expect(cubit.state.parkedResume.contains(0), primary);
      });

      test('Multi and Free Record-mode presses only select', () {
        for (final mode in [LooperMode.multi, LooperMode.free]) {
          setEngine(sections, looperMode: mode);
          cubit.trackPressed(1);
          expect(cubit.state.cursor, 1);
        }
        verifyNever(() => looper.play(channel: any(named: 'channel')));
      });

      test("Song's Mute mode only toggles a section's mute", () {
        setEngine(sections, looperMode: LooperMode.song);
        cubit
          ..setMode(InteractionMode.mute)
          ..trackPressed(1)
          ..trackPressed(0);
        verify(() => looper.setMute(muted: true, channel: 1)).called(1);
        verify(() => looper.setMute(muted: true)).called(1);
        cubit.trackPressed(2); // empty: nothing to mute
        verifyNever(
          () => looper.setMute(muted: any(named: 'muted'), channel: 2),
        );
        verifyNever(() => looper.play(channel: any(named: 'channel')));
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 48000,
              muted: true,
            ),
          ]),
          looperMode: LooperMode.song,
        );
        cubit.trackPressed(1);
        verify(() => looper.setMute(muted: false, channel: 1)).called(1);
        verifyNever(() => looper.play(channel: any(named: 'channel')));
      });

      test('Rec/Play while a section plays never asks for another', () {
        setEngine(sections, looperMode: LooperMode.song);
        cubit
          ..setMode(InteractionMode.mute)
          ..recPlay();
        verifyNever(() => looper.play(channel: any(named: 'channel')));
        setEngine(sections, looperMode: LooperMode.song, songQueuedTrack: 5);
        cubit.recPlay();
        verifyNever(() => looper.play(channel: any(named: 'channel')));
      });

      test('Stop stops the playing section and the one that waits', () {
        setEngine(sections, looperMode: LooperMode.song, songQueuedTrack: 1);
        cubit
          ..setMode(InteractionMode.mute)
          ..stop();
        verify(() => looper.stopTrack()).called(1);
        verify(() => looper.stopTrack(channel: 1)).called(1);
        verifyNever(() => looper.stopTrack(channel: 5));
        expect(cubit.state.parkedResume, {0});
      });

      test('Stop stops a section the engine started after the last poll', () {
        final parked = _tracksWith(const [
          Track(state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 5, state: TrackState.stopped, lengthFrames: 48000),
        ]);
        setEngine(parked, looperMode: LooperMode.song);
        cubit.setMode(InteractionMode.mute);
        when(() => looper.state).thenReturn(
          _stateWith(
            _tracksWith(const [
              Track(state: TrackState.stopped, lengthFrames: 48000),
              Track(channel: 5, state: TrackState.playing, lengthFrames: 48000),
            ]),
            looperMode: LooperMode.song,
          ),
        );
        cubit.stop();
        verify(() => looper.stopTrack(channel: 5)).called(1);
        verifyNever(() => looper.stopTrack());
        expect(cubit.state.parkedResume, {5});
      });

      test('Stop latches the section the engine plays now, even when the '
          'handoff landed after the last poll', () {
        setEngine(sections, looperMode: LooperMode.song, songQueuedTrack: 1);
        cubit.setMode(InteractionMode.mute);
        // The engine handed off to section 1; the cubit has not polled yet.
        when(() => looper.state).thenReturn(
          _stateWith(
            _tracksWith(const [
              Track(state: TrackState.stopped, lengthFrames: 48000),
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
              Track(channel: 5, state: TrackState.stopped, lengthFrames: 48000),
            ]),
            looperMode: LooperMode.song,
          ),
        );
        cubit.stop();
        verify(() => looper.stopTrack()).called(1);
        verify(() => looper.stopTrack(channel: 1)).called(1);
        verifyNever(() => looper.stopTrack(channel: 5));
        expect(cubit.state.parkedResume, {1});
      });

      test('a parked Stop sends nothing', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 5, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..stop();
        verifyNever(() => looper.stopTrack(channel: any(named: 'channel')));
      });

      test(
        'entering Mute keeps the section a Stop in another mode latched',
        () {
          final playing = _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
          ]);
          setEngine(playing, looperMode: LooperMode.song);
          cubit
            ..setMode(InteractionMode.fade)
            ..stop();
          expect(cubit.state.parkedResume, {2});
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.stopped, lengthFrames: 48000),
              Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
            ]),
            looperMode: LooperMode.song,
          );
          cubit
            ..setMode(InteractionMode.mute)
            ..recPlay();
          verify(() => looper.play(channel: 2)).called(1);
          verifyNever(() => looper.play());
        },
      );

      test('Stop then Rec/Play starts only the section that was playing', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 5, state: TrackState.playing, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
        );
        cubit
          ..setMode(InteractionMode.mute)
          ..stop();
        expect(cubit.state.parkedResume, {5});
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 5, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
        );
        cubit.recPlay();
        verify(() => looper.play(channel: 5)).called(1);
        verifyNever(() => looper.play());
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 5, state: TrackState.playing, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
        );
        expect(cubit.state.parkedResume, isEmpty);
      });

      test('parked with nothing latched starts the selected section, else the '
          'first', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 5, state: TrackState.stopped, lengthFrames: 48000),
          ]),
          looperMode: LooperMode.song,
        );
        cubit
          ..selectTrack(5)
          ..setMode(InteractionMode.mute)
          ..recPlay();
        verify(() => looper.play(channel: 5)).called(1);
        verifyNever(() => looper.play());
        cubit
          ..setMode(InteractionMode.record)
          ..selectTrack(3)
          ..setMode(InteractionMode.mute)
          ..recPlay();
        verify(() => looper.play()).called(1);
      });

      test('a bank B switch asks for its own section', () async {
        setEngine(sections, looperMode: LooperMode.song);
        cubit.browseBank(1);
        transport.press(PedalButton.track2, down: true);
        await pumpEventQueue();
        verify(() => looper.play(channel: 5)).called(1);
        verifyNever(() => looper.play(channel: 1));
      });

      test('the pedal frame fills the waiting section on the plate in Record '
          'mode, in the colour of what it waits to do', () async {
        setEngine(sections, looperMode: LooperMode.song);
        var state = _stateWith(
          sections,
          looperMode: LooperMode.song,
          songQueuedTrack: 1,
          songQueueProgress: 0.25,
        );
        when(() => looper.state).thenReturn(state);
        looperStates.add(state);
        await pumpEventQueue();
        var frame = transport.lastFrame!;
        expect(frame.queuedButton, PedalButton.track2);
        expect(frame.queuedProgress, 63);
        expect(frame.isOn(PedalButton.track2), isTrue);
        expect(frame.trackLeds[1], PedalTrackLed.green);
        state = _stateWith(
          sections,
          looperMode: LooperMode.song,
          songQueuedTrack: 1,
          songQueueProgress: 0.25,
          songQueueRecord: true,
        );
        when(() => looper.state).thenReturn(state);
        looperStates.add(state);
        await pumpEventQueue();
        frame = transport.lastFrame!;
        expect(frame.queuedButton, PedalButton.track2);
        expect(frame.trackLeds[1], PedalTrackLed.red);
        cubit.setMode(InteractionMode.mute); // Mute mode shows mutes
        await pumpEventQueue();
        expect(transport.lastFrame!.queuedButton, isNull);
      });

      test('Multi keeps its mute and resume meaning', () {
        setEngine(sections);
        cubit
          ..setMode(InteractionMode.mute)
          ..trackPressed(1);
        verify(() => looper.setMute(muted: false, channel: 1)).called(1);
        verify(() => looper.play(channel: 1)).called(1);
      });
    });

    group('clearAll', () {
      test(
        'wipes content AND redo-able tracks, unmuting and persisting',
        () async {
          setEngine(
            _tracksWith(const [
              Track(
                state: TrackState.playing,
                muted: true,
                lengthFrames: 48000,
              ),
              Track(channel: 1, redoDepth: 2), // undone-to-empty
            ]),
          );
          cubit
            ..toggleMode()
            ..selectTrack(5)
            ..clearAll();

          // One grouped edit: content AND the redo-able track, nothing else.
          verify(() => looper.clearAll([0, 1])).called(1);
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
          verify(() => looper.setMute(muted: false)).called(1);
          verify(() => looper.setMute(muted: false, channel: 1)).called(1);

          // The whole-rig reset: Record again, the selection and its bank
          // kept (#1960).
          expect(cubit.state.mode, InteractionMode.record);
          expect(cubit.state.cursor, 5);
          expect(cubit.state.activeBank, 1);
          expect(cubit.state.parkedResume, isEmpty);

          // The unmute persists per lane (lane 0 default when none reported).
          await Future<void>.delayed(Duration.zero);
          expect(await settings.loadLaneMute(0, 0), isFalse);
          expect(await settings.loadLaneMute(1, 0), isFalse);
        },
      );
    });

    group('undoClearAll', () {
      test('delegates whole-rig recovery to the repository', () {
        when(() => looper.undoClearAll()).thenReturn(EngineResult.ok);
        setEngine(
          _tracksWith(const [
            Track(clearRestore: true),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );

        cubit.undoClearAll();

        // The repository owns the group and the per-track fallback; the cubit
        // never picks a channel itself.
        verify(() => looper.undoClearAll()).called(1);
        verifyNever(() => looper.undo(channel: any(named: 'channel')));
        verifyNever(() => looper.undo());
      });

      test('does not re-home the overlay (unlike clearAll)', () {
        setEngine(_tracksWith(const [Track(channel: 2, clearRestore: true)]));
        cubit
          ..toggleMode() // leave record mode
          ..selectTrack(5); // move the cursor off home
        final before = cubit.state;

        cubit.undoClearAll();

        // Recovery restores the rig the user had — cursor and mode included.
        expect(cubit.state.mode, before.mode);
        expect(cubit.state.cursor, before.cursor);
      });

      test(
        'clearAll bumps clearAllPulse when a content track is cleared',
        () async {
          setEngine(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
            ]),
          );
          final before = cubit.state.clearAllPulse;

          cubit.clearAll();

          // The pulse is the cue the tracks view's undo toast listens for.
          expect(cubit.state.clearAllPulse, before + 1);
        },
      );

      test(
        'clearAll leaves clearAllPulse untouched when nothing to restore',
        () async {
          setEngine(_emptyTracks());
          final before = cubit.state.clearAllPulse;

          cubit.clearAll();

          expect(cubit.state.clearAllPulse, before);
        },
      );
    });

    // The repository decides what an Undo on an empty track restores after a
    // clear-all (looper_repository_test, #1634). These pin that the pedal and
    // an assigned Undo hand it the re-homed cursor track, not a guess of
    // their own, so every surface gets the same answer.
    group('Undo after a clear-all (#1634)', () {
      Future<void> tapUndo() async {
        transport
          ..press(PedalButton.undo, down: true)
          ..press(PedalButton.undo, down: false);
        await pumpEventQueue();
      }

      /// Content on track 3 only, cleared from the pedal surface: the engine
      /// then reports track 3 empty with its restore point, and the clear
      /// re-homed the cursor to the empty track 1.
      Future<void> clearTrackThree(ControlCubit target) async {
        setEngine(
          _tracksWith(const [
            Track(channel: 2, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        target.clearAll();
        verify(() => looper.clearAll([2])).called(1);
        setEngine(_tracksWith(const [Track(channel: 2, clearRestore: true)]));
      }

      test(
        'the Undo pedal asks the repository to undo the empty track 1',
        () async {
          await clearTrackThree(cubit);
          expect(cubit.state.cursor, 0);

          await tapUndo();

          verify(() => looper.undo()).called(1);
          verifyNever(() => looper.undo(channel: 2));
        },
      );

      test('a MIDI Undo command asks the same of the repository', () async {
        final midi = _Midi(settings);
        final fade = testFadeSettings();
        final midiCubit = ControlCubit(
          sessions: SessionControls(),
          log: silentLog,
          fxPersistence: FxChainPersistence(looper: looper),
          looper: looper,
          mixSettings: testMixSettings(looper),
          pedal: pedal,
          settings: settings,
          performance: performance,
          takeLocked: () => takeIsLocked,
          fadeSettings: fade,
          ownedValues: OwnedValuePort(
            looper: looper,
            clickVolume: FakeClickVolumeControl(),
            clickMode: FakeClickModeControl(),
            recordStart: FakeRecordStartControl(),
            decay: FakeDecayControl(),
            oneShot: FakeOneShotControl(),
            recordLength: FakeRecordLengthControl(),
            recordTiming: FakeRecordTimingControl(),
            fade: fade,
          ),
          midiDevices: midi,
          tunerSettings: TunerSettings(settings: settings),
        );
        try {
          await midiCubit.load();
          final owner = Object();
          midiCubit.beginMidiEdit(device: 'test-midi', owner: owner);
          final saved = await midiCubit.saveMidiMapping(
            MidiMapping(
              id: 'draft',
              source: MidiSource(
                device: 'test-midi',
                kind: ControllerSourceKind.midiCc,
                number: 21,
              ),
              behavior: MidiBehavior.momentary,
              controls: [
                MidiActionControl(
                  key: const CommandAction(ControlCommand.undo).key,
                ),
              ],
            ),
            owner: owner,
            create: true,
          );
          expect(saved.saved, isTrue);
          midiCubit.endMidiEdit(owner);
          await clearTrackThree(midiCubit);

          midi.push(21, 127);
          await pumpEventQueue();

          verify(() => looper.undo()).called(1);
          verifyNever(() => looper.undo(channel: 2));
        } finally {
          await midiCubit.close();
          await midi.dispose();
        }
      });
    });

    group('performance recording (D-PEDAL)', () {
      Future<void> holdBank() async {
        transport.press(PedalButton.bank, down: true);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        transport.press(PedalButton.bank, down: false);
      }

      test('togglePerformanceRecord arms the repository when unarmed, then '
          'disarms it on a second call', () async {
        expect(performance.armedDirectory, isNull);
        wireRecorder();

        final armed = awaitStatus(performance, PerformanceCaptureStatus.armed);
        cubit.togglePerformanceRecord();
        await armed;
        expect(performance.armedDirectory, isNotNull);

        // Past disarm's double-press guard window (D-GUARD) — this test
        // proves the toggle mechanic, not the guard itself.
        clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);

        // `done`, not merely "no longer armed": disarm passes through
        // `finalizing` and only clears the directory at the end of it, so a
        // wait that stops at the first non-armed status reads it too early.
        final disarmed = awaitStatus(
          performance,
          PerformanceCaptureStatus.done,
        );
        cubit.togglePerformanceRecord();
        await disarmed;
        expect(performance.armedDirectory, isNull);
      });

      test('a Bank hold with a USB drive chosen records on the drive, and a '
          'second hold stops the take', () async {
        final mount = '${tempDir.path}/media/1-SEGNO_USB';
        Directory(mount).createSync(recursive: true);
        final client = FakeUsbStorageClient(
          initial: [
            RemovableVolumeRecord(
              generation: 1,
              kname: 'sda1',
              fingerprint: 'SanDisk_Ultra_4C530001-1A2B-3C4D',
              label: 'SEGNO USB',
              fsType: 'exfat',
              mountPoint: mount,
              sizeBytes: 32000000000,
              status: RemovableVolumeRecordStatus.mounted,
              readOnly: false,
              writeBytesPerSecond: 16777216,
            ),
          ],
        );
        addTearDown(client.dispose);
        final storage = StorageRepository(
          guards: GuardRegistry(),
          client: client,
          exportsRoot: () async => tempDir.path,
          volumeSpace: (_) => null,
          storageIo: const le.NativeStorageIo(),
        );
        addTearDown(storage.dispose);
        await pumpEventQueue();
        wireRecorder(
          storage: storage,
          destination: const StorageDestination.removable(1),
        );

        final armed = awaitStatus(performance, PerformanceCaptureStatus.armed);
        await holdBank();
        await armed;
        await pumpEventQueue();
        expect(
          performance.armedDirectory,
          startsWith(
            '$mount/${PerformanceRecorderCubit.usbPerformancesDirectory}/',
          ),
        );
        expect(transport.lastFrame?.performanceArmed, isTrue);

        clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
        final stopped = awaitStatus(performance, PerformanceCaptureStatus.done);
        await holdBank();
        await stopped;
        expect(performance.armedDirectory, isNull);
        expect(cubit.state.assignedActionFailure, 0);
      });

      test('a stop the engine refuses adds no notice to the one the stage '
          'shows, and the take goes on', () async {
        final recorder = wireRecorder();
        final armed = awaitStatus(performance, PerformanceCaptureStatus.armed);
        await holdBank();
        await armed;
        await pumpEventQueue();

        clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
        performanceEngine.perfDisarmResult = le.EngineResult.device;
        await holdBank();
        await pumpEventQueue();
        expect(recorder.state, isA<PerformanceRecorderArmed>());
        expect(cubit.state.assignedActionFailure, 0);
        expect(transport.lastFrame?.performanceArmed, isTrue);
        performanceEngine.perfDisarmResult = le.EngineResult.ok;
      });

      test('a Bank hold on a nearly full disk is refused with the low-disk '
          'notice alone', () async {
        final recorder = wireRecorder(freeBytes: 1);
        await holdBank();
        await pumpEventQueue();
        expect(performance.armedDirectory, isNull);
        expect(
          recorder.state,
          const PerformanceRecorderIdle(lowDiskBlocked: true, refusal: 1),
        );
        expect(cubit.state.assignedActionFailure, 0);
        expect(transport.lastFrame?.performanceArmed, isFalse);
      });

      test('a Bank hold the engine refuses says so once', () async {
        performanceEngine.perfArmResult = le.EngineResult.invalid;
        final recorder = wireRecorder();
        final refused = cubit.stream
            .firstWhere((state) => state.assignedActionFailure > 0)
            .timeout(const Duration(seconds: 5));
        await holdBank();
        await refused;
        await pumpEventQueue();
        expect(cubit.state.assignedActionFailure, 1);
        expect(
          cubit.state.assignedActionRefusal,
          const CommandAction(ControlCommand.recordPerformance),
        );
        expect(recorder.state, const PerformanceRecorderIdle());
        expect(transport.lastFrame?.performanceArmed, isFalse);
      });

      test(
        '_onPerformanceStatus reactivity: an external arm() (bypassing '
        "this cubit's own method) is still reflected in the projected frame",
        () async {
          transport.sent.clear();

          // Drive the repository directly — not through
          // cubit.togglePerformanceRecord() — to prove the cubit reacts to
          // the shared captureStatus stream regardless of who triggered it
          // (mirrors PerformanceRecorderCubit's own reactive design).
          await performance.arm();
          await pumpEventQueue();

          final frame = transport.lastFrame;
          expect(frame?.performanceArmed, isTrue);

          await performance.disarmAndFinalize();
          await pumpEventQueue();

          final disarmedFrame = transport.lastFrame;
          expect(disarmedFrame?.performanceArmed, isFalse);
        },
      );
    });

    group('undo / redo / encoder', () {
      test('undo and redo pass straight through to the repository', () {
        cubit
          ..undo(3)
          ..redo(5);
        verify(() => looper.undo(channel: 3)).called(1);
        verify(() => looper.redo(channel: 5)).called(1);
        verifyNever(() => looper.clear(channel: any(named: 'channel')));
      });

      test('encoderTurned accumulates the master gain and clamps at 0', () {
        cubit.encoderTurned(-8); // 1.0 - 8/64
        final captured = verify(() => looper.setMasterGain(captureAny()))
            .captured;
        expect(captured.single, closeTo(1 - 8 / 64, 1e-9));

        cubit.encoderTurned(-64); // clamps at 0
        final clamped = verify(() => looper.setMasterGain(captureAny()))
            .captured;
        expect(clamped.single, 0.0);
      });
    });

    group('looper reducer (the invalidation table)', () {
      test('clamps the cursor when the track list shrinks', () {
        cubit.selectTrack(7);
        expect(cubit.state.cursor, 7);

        setEngine(_emptyTracks(4));
        expect(cubit.state.cursor, 3);
        expect(cubit.state.activeBank, 0); // follows the clamped cursor
      });

      test('prunes parkedResume of emptied tracks', () {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        cubit.toggleMode(); // parkedResume = {0, 1}
        // Track 1 empties (undo-to-empty / clear): it drops from the set.
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.stopped, lengthFrames: 48000),
          ]),
        );
        expect(cubit.state.parkedResume, {0});
      });

      test('keeps capturing tracks in the stored sets', () {
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        cubit.toggleMode(); // capture survives; parkedResume = {0}
        expect(cubit.state.parkedResume, {0});
        setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
        expect(cubit.state.parkedResume, {0}); // finishing a loop: kept
      });

      test('a no-change snapshot does not emit', () {
        final emits = <ControlState>[];
        final sub = cubit.stream.listen(emits.add);

        setEngine(_emptyTracks());
        expect(emits, isEmpty);
        unawaited(sub.cancel());
      });
    });

    group('pedal decode (events in via PedalRepository)', () {
      test('Rec/Play decodes into the record intent on the cursor', () async {
        transport.press(PedalButton.recPlay, down: true);
        await pumpEventQueue();
        verify(() => looper.record()).called(1);
      });

      test('Mode toggles the shared mode', () async {
        // A tap (press + quick release) — mode now rides the same
        // tap-vs-long-press split as undo (D-PEDAL): a bare press alone no
        // longer toggles it.
        transport
          ..press(PedalButton.mode, down: true)
          ..press(PedalButton.mode, down: false);
        await pumpEventQueue();
        expect(cubit.state.mode, InteractionMode.mute);
      });

      test('Bank toggles the active bank and keeps the cursor', () async {
        transport
          ..press(PedalButton.bank, down: true)
          ..press(PedalButton.bank, down: false);
        await pumpEventQueue();
        expect(cubit.state.activeBank, 1);
        expect(cubit.state.cursor, 0);
      });

      test('a track press targets the visible bank base', () async {
        transport
          ..press(PedalButton.bank, down: true)
          ..press(PedalButton.bank, down: false); // -> bank B
        await pumpEventQueue();
        transport.press(PedalButton.track3, down: true);
        await pumpEventQueue();
        // track3 == index 2, bank B base 4 -> channel 6 (idle press selects).
        expect(cubit.state.cursor, 6);
      });

      test('the encoder drives the master gain', () async {
        cubit.encoderTurned(-8); // -8 detents, routed by EncoderNavigation
        await pumpEventQueue();
        verify(() => looper.setMasterGain(any())).called(1);
      });

      test('Clear decodes into the unified clear-all', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, muted: true, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        transport.press(PedalButton.clear, down: true);
        await pumpEventQueue();

        verify(() => looper.clearAll([0, 1])).called(1);
        verifyNever(() => looper.clear(channel: any(named: 'channel')));
        verify(() => looper.setMute(muted: false)).called(1);
        verify(() => looper.setMute(muted: false, channel: 1)).called(1);
        expect(cubit.state.mode, InteractionMode.record);
        expect(cubit.state.cursor, 0);
      });

      group('undo press timing', () {
        test('tap undoes the cursor track', () async {
          transport
            ..press(PedalButton.undo, down: true) // press
            ..press(PedalButton.undo, down: false); // quick release == tap
          await pumpEventQueue();

          verify(() => looper.undo()).called(1);
          verifyNever(() => looper.redo(channel: any(named: 'channel')));
          verifyNever(() => looper.clear(channel: any(named: 'channel')));
        });

        test('the undo target is latched at press time', () async {
          transport.press(PedalButton.undo, down: true); // press, cursor 0
          await pumpEventQueue();
          // An on-screen click mid-hold must not retarget the committed
          // action.
          cubit.selectTrack(3);
          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();

          verify(() => looper.undo()).called(1); // channel 0, not 3
          verifyNever(() => looper.undo(channel: 3));
        });

        test('long-press redoes instead', () async {
          transport.press(PedalButton.undo, down: true);
          // Default long-press threshold is 800 ms.
          await Future<void>.delayed(const Duration(milliseconds: 850));
          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();

          verify(() => looper.redo()).called(1);
          verifyNever(() => looper.undo(channel: any(named: 'channel')));
        });

        test('a release with no matching press is inert — the on-screen '
            'plate note-offs every held switch as it leaves the tree, and an '
            'unpaired one must not fire a tap', () async {
          transport.press(PedalButton.undo, down: false); // release only
          await pumpEventQueue();

          verifyNever(() => looper.undo(channel: any(named: 'channel')));
          verifyNever(() => looper.redo(channel: any(named: 'channel')));
        });

        test('a second release after a completed tap fires nothing', () async {
          transport
            ..press(PedalButton.undo, down: true)
            ..press(PedalButton.undo, down: false);
          await pumpEventQueue();
          verify(() => looper.undo()).called(1);

          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();

          verifyNever(() => looper.undo(channel: any(named: 'channel')));
        });
      });

      group('MODE and Bank gesture timing', () {
        test('MODE tap enters Mute and never arms performance', () async {
          transport
            ..press(PedalButton.mode, down: true)
            ..press(PedalButton.mode, down: false);
          await pumpEventQueue();
          expect(cubit.state.mode, InteractionMode.mute);
          expect(performance.armedDirectory, isNull);
        });

        test(
          'MODE Hold enters Custom at 800 ms and does not run Press',
          () async {
            transport.press(PedalButton.mode, down: true);
            await pumpEventQueue();
            expect(cubit.state.mode, InteractionMode.record);
            await Future<void>.delayed(const Duration(milliseconds: 850));
            expect(cubit.state.mode, InteractionMode.custom);
            transport.press(PedalButton.mode, down: false);
            await pumpEventQueue();
            expect(cubit.state.mode, InteractionMode.custom);
            expect(performance.armedDirectory, isNull);
          },
        );

        test(
          'Bank Hold arms then disarms performance without paging',
          () async {
            wireRecorder();
            final armed = awaitStatus(
              performance,
              PerformanceCaptureStatus.armed,
            );
            transport.press(PedalButton.bank, down: true);
            await Future<void>.delayed(const Duration(milliseconds: 850));
            transport.press(PedalButton.bank, down: false);
            await armed;
            expect(cubit.state.activeBank, 0);
            expect(performance.armedDirectory, isNotNull);

            clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
            final done = awaitStatus(
              performance,
              PerformanceCaptureStatus.done,
            );
            transport.press(PedalButton.bank, down: true);
            await Future<void>.delayed(const Duration(milliseconds: 850));
            transport.press(PedalButton.bank, down: false);
            await done;
            expect(cubit.state.activeBank, 0);
            expect(performance.armedDirectory, isNull);
          },
        );

        test('unmatched MODE release cannot run Press', () async {
          transport.press(PedalButton.mode, down: false);
          await pumpEventQueue();
          expect(cubit.state.mode, InteractionMode.record);
        });
      });
    });

    group('pedal remap (part 6b)', () {
      /// The Track-stage chain on channel 3, and one slot inside it.
      const chain3 = FxChainTarget(FxAddress(stage: FxStage.track, index: 3));
      const slotB = FxSlotTarget(
        address: FxAddress(stage: FxStage.track, index: 3),
        slotId: 'b',
      );

      PedalBinding bind(
        PedalButton button, {
        int? bank,
        FxBindingTarget target = chain3,
        BindingBehavior behavior = BindingBehavior.toggle,
        String? rawTarget,
      }) => PedalBinding(
        key: PedalBindingKey(button: button, bank: bank),
        target: rawTarget ?? target.canonicalString(),
        behavior: behavior,
      );

      Future<void> stomp(PedalButton button) async {
        transport
          ..press(button, down: true)
          ..press(button, down: false);
        await pumpEventQueue();
      }

      Future<void> press(PedalButton button) async {
        transport.press(button, down: true);
        await pumpEventQueue();
      }

      Future<void> release(PedalButton button) async {
        transport.press(button, down: false);
        await pumpEventQueue();
      }

      setUp(() {
        // A real chain on channel 3 so its flag is stompable, with two slots
        // so a slot binding has something to point at.
        trackChains[3] = [
          BuiltInEffect(type: TrackEffectType.drive, slotId: 'a'),
          BuiltInEffect(type: TrackEffectType.reverb, slotId: 'b'),
        ];
        setEngine(_tracksWith([Track(channel: 3, effects: trackChains[3]!)]));
        cubit.setMode(InteractionMode.fx);
      });

      group('Press and Hold assignment', () {
        const chain0 = FxChainTarget(FxAddress(stage: FxStage.track));

        Future<void> assign({BindingScope scope = BindingScope.fixed}) async {
          trackChains[0] = [BuiltInEffect(type: TrackEffectType.drive)];
          await cubit.setGlobalBindings(
            PedalBindingSet([
              PedalBinding(
                key: const PedalBindingKey(button: PedalButton.track1, bank: 0),
                target: chain3.canonicalString(),
                holdTarget: chain0.canonicalString(),
                holdScope: scope,
              ),
            ]),
          );
        }

        test('short release fires Press once; Hold suppresses Press', () async {
          await assign();
          await press(PedalButton.track1);
          expect(chainEnabled, isEmpty, reason: 'down alone chooses neither');
          await release(PedalButton.track1);
          expect(chainEnabled[3], isFalse);
          expect(chainEnabled.containsKey(0), isFalse);

          await press(PedalButton.track1);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          expect(chainEnabled[0], isFalse, reason: 'Hold fires while down');
          await release(PedalButton.track1);
          expect(chainEnabled[3], isFalse, reason: 'no second Press');
        });

        test('selected Hold follows cursor before firing', () async {
          await assign(scope: BindingScope.selected);
          chainEnabled[0] = false;
          chainEnabled[3] = true;
          cubit.selectTrack(0);
          await press(PedalButton.track1);
          cubit.selectTrack(3);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          expect(chainEnabled[3], isFalse, reason: 'cursor at fire time');
          expect(chainEnabled[0], isFalse, reason: 'old selection untouched');
          await release(PedalButton.track1);
        });

        test('the light keeps to its Press after its Hold fired', () async {
          await assign(scope: BindingScope.selected);
          chainEnabled[0] = true;
          chainEnabled[3] = true;
          cubit.selectTrack(0);
          expect(transport.lastFrame?.trackLeds[0], isNot(PedalTrackLed.off));
          await press(PedalButton.track1);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          expect(chainEnabled[0], isFalse);
          expect(chainEnabled[3], isTrue);
          expect(transport.lastFrame?.trackLeds[0], isNot(PedalTrackLed.off));
          await release(PedalButton.track1);
        });

        test('take lock after down cancels Hold and short release', () async {
          await assign();
          await press(PedalButton.track1);
          takeIsLocked = true;
          await Future<void>.delayed(const Duration(milliseconds: 850));
          await release(PedalButton.track1);
          expect(chainEnabled, isEmpty);
        });

        test('a session load retires a pending hold', () async {
          await assign();
          await press(PedalButton.track1);
          sessions.sessionLoaded();
          await Future<void>.delayed(const Duration(milliseconds: 850));
          await release(PedalButton.track1);
          expect(chainEnabled, isEmpty);
        });

        test(
          'session revision fences Hold before binding recall completes',
          () async {
            var session = 0;
            when(() => looper.sessionRevision).thenAnswer((_) => session);
            await assign();
            await press(PedalButton.track1);
            session =
                1; // applySession begins before the session says it loaded
            await Future<void>.delayed(const Duration(milliseconds: 850));
            await release(PedalButton.track1);
            expect(chainEnabled, isEmpty);
          },
        );

        test('a press that waited through a Bounce still acts', () async {
          // Only a Record over a source it cleared is refused.
          var bounces = 0;
          when(() => looper.bounceRevision).thenAnswer((_) => bounces);
          await assign();
          await press(PedalButton.track1);
          bounces = 1;
          await release(PedalButton.track1);
          expect(chainEnabled, isNotEmpty);
        });

        test(
          'selected momentary restores its fired track after cursor moves',
          () async {
            trackChains[0] = [BuiltInEffect(type: TrackEffectType.drive)];
            chainEnabled[0] = false;
            chainEnabled[3] = true;
            await cubit.setGlobalBindings(
              PedalBindingSet([
                PedalBinding(
                  key: const PedalBindingKey(
                    button: PedalButton.track1,
                    bank: 0,
                  ),
                  target: chain3.canonicalString(),
                  behavior: BindingBehavior.momentary,
                  scope: BindingScope.selected,
                ),
              ]),
            );
            cubit.selectTrack(0);
            await press(PedalButton.track1);
            expect(chainEnabled[0], isTrue);
            cubit.selectTrack(3);
            await release(PedalButton.track1);
            expect(chainEnabled[0], isFalse);
            expect(chainEnabled[3], isTrue);
          },
        );

        test(
          'refused momentary has no latch; refused restore retries',
          () async {
            chainEnabled[3] = false;
            var refuseEnable = true;
            var refuseRestore = false;
            final recipeApplied = Completer<EngineResult>();
            when(
              () => looper.settleFxRecipes(
                waitForCallback: true,
                cancelled: any(named: 'cancelled'),
              ),
            ).thenAnswer((_) => recipeApplied.future);
            when(
              () => looper.setTrackChainEnabled(
                channel: any(named: 'channel'),
                enabled: any(named: 'enabled'),
              ),
            ).thenAnswer((call) {
              final enabled = call.namedArguments[#enabled] as bool;
              if ((enabled && refuseEnable) || (!enabled && refuseRestore)) {
                return EngineResult.notReady;
              }
              chainEnabled[call.namedArguments[#channel] as int] = enabled;
              return EngineResult.ok;
            });
            await cubit.setGlobalBindings(
              PedalBindingSet([
                PedalBinding(
                  key: const PedalBindingKey(
                    button: PedalButton.track1,
                    bank: 0,
                  ),
                  target: chain3.canonicalString(),
                  behavior: BindingBehavior.momentary,
                ),
              ]),
            );

            await press(PedalButton.track1);
            expect(chainEnabled[3], isFalse);
            expect(cubit.state.heldMomentary, isEmpty);
            await release(PedalButton.track1);

            refuseEnable = false;
            await press(PedalButton.track1);
            expect(chainEnabled[3], isTrue);
            refuseRestore = true;
            await release(PedalButton.track1);
            expect(chainEnabled[3], isTrue);
            expect(cubit.state.heldMomentary, isNotEmpty);

            refuseRestore = false;
            recipeApplied.complete(EngineResult.ok);
            // No LooperState change accompanies this callback acknowledgment.
            await pumpEventQueue();
            expect(chainEnabled[3], isFalse);
            expect(cubit.state.heldMomentary, isEmpty);
          },
        );

        test(
          'a pedal does nothing to a chain at rest, but ends what it held on '
          'it (SEG-256)',
          () async {
            const chain = FxChainTarget(
              FxAddress(stage: FxStage.input, index: 1),
            );
            var on = false;
            var rests = true;
            when(() => looper.allMonitors())
                .thenReturn({1: const InputMonitor(input: 1)});
            when(() => looper.monitorEffects(1)).thenReturn(const []);
            when(() => looper.inputChainRests(1)).thenAnswer((_) => rests);
            when(() => looper.monitorChainEnabled(1)).thenAnswer((_) => on);
            when(
              () => looper.setMonitorChainEnabled(
                input: 1,
                enabled: any(named: 'enabled'),
              ),
            ).thenAnswer((call) {
              on = call.namedArguments[#enabled] as bool;
              return EngineResult.ok;
            });
            await cubit.setGlobalBindings(
              PedalBindingSet([
                PedalBinding(
                  key: const PedalBindingKey(
                    button: PedalButton.track1,
                    bank: 0,
                  ),
                  target: chain.canonicalString(),
                  behavior: BindingBehavior.momentary,
                ),
              ]),
            );
            await press(PedalButton.track1);
            expect(on, isFalse);
            expect(cubit.state.heldMomentary, isEmpty);
            await release(PedalButton.track1);
            expect(on, isFalse);

            rests = false;
            await press(PedalButton.track1);
            expect(on, isTrue);
            rests = true;
            await release(PedalButton.track1);
            expect(on, isFalse);
          },
        );

        test(
          'removed stable slot cannot block a replacement assignment',
          () async {
            trackChains[3] = [
              BuiltInEffect(
                type: TrackEffectType.drive,
                slotId: 'old',
                enabled: false,
              ),
            ];
            await cubit.setGlobalBindings(
              PedalBindingSet([
                PedalBinding(
                  key: const PedalBindingKey(
                    button: PedalButton.track1,
                    bank: 0,
                  ),
                  target: const FxSlotTarget(
                    address: FxAddress(stage: FxStage.track, index: 3),
                    slotId: 'old',
                  ).canonicalString(),
                  behavior: BindingBehavior.momentary,
                ),
              ]),
            );
            await press(PedalButton.track1);
            expect(trackChains[3]!.single.enabled, isTrue);
            trackChains[3] = [
              BuiltInEffect(type: TrackEffectType.reverb, slotId: 'new'),
            ];
            await release(PedalButton.track1);
            await cubit.setGlobalBindings(
              PedalBindingSet([
                PedalBinding(
                  key: const PedalBindingKey(
                    button: PedalButton.track1,
                    bank: 0,
                  ),
                  target: const FxSlotTarget(
                    address: FxAddress(stage: FxStage.track, index: 3),
                    slotId: 'new',
                  ).canonicalString(),
                ),
              ]),
            );
            await stomp(PedalButton.track1);
            expect(trackChains[3]!.single.enabled, isFalse);
            expect(cubit.state.heldMomentary, isEmpty);
          },
        );
      });

      group('what the LED reports', () {
        test(
          'a bound switch lights from its own target, not the track',
          () async {
            // track1 bound to channel 3's chain, so its LED must follow THAT
            // chain — channel 0's is a different flag, and stomping the switch
            // never touches it.
            await cubit.setGlobalBindings(
              PedalBindingSet([bind(PedalButton.track1, bank: 0)]),
            );
            cubit.setMode(InteractionMode.fx);
            await pumpEventQueue();
            transport.sent.clear();
            await stomp(PedalButton.track1);
            await pumpEventQueue();

            expect(chainEnabled[3], isFalse, reason: 'the bound chain is off');
            expect(
              transport.lastFrame?.trackLeds[0],
              PedalTrackLed.off,
              reason: 'the LED follows the bound chain it just switched off',
            );
          },
        );

        test('a stale binding lights nothing', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(PedalButton.track1, bank: 0, rawTarget: 'not-a-target'),
            ]),
          );
          await pumpEventQueue();

          // The last push is the current projection: the cubit pushes on
          // every change and the diff only ever suppresses an identical frame.
          // R25: a binding that names nothing writes nothing and lights
          // nothing. Falling back to the channel's own chain would light for
          // a chain the switch does not drive.
          expect(transport.lastFrame?.trackLeds[0], PedalTrackLed.off);
        });
      });

      group('dispatch', () {
        test('a bound button overrides its contextual default', () async {
          // Unbound, track1 in bank A stomps channel 0's own chain.
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.track1, bank: 0)]),
          );
          await stomp(PedalButton.track1);

          expect(chainEnabled[3], isFalse, reason: 'the BOUND chain flipped');
          verifyNever(
            () => looper.setTrackChainEnabled(channel: 0, enabled: false),
          );
        });

        test(
          'an UNBOUND button keeps its part 5b contextual behavior',
          () async {
            await cubit.setGlobalBindings(
              PedalBindingSet([bind(PedalButton.track1, bank: 0)]),
            );
            await stomp(PedalButton.track2);

            expect(chainEnabled[1], isFalse, reason: 'contextual: channel 1');
            expect(chainEnabled.containsKey(3), isFalse);
          },
        );

        test('bindings are INERT outside FX mode — the transport modes are '
            'not a surface a remap may shadow', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.stop)]),
          );
          cubit.setMode(InteractionMode.record);
          await stomp(PedalButton.stop);

          expect(chainEnabled.containsKey(3), isFalse);
        });

        test('a toggle binding flips the target back and forth', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.clear)]),
          );
          await stomp(PedalButton.clear);
          expect(chainEnabled[3], isFalse);
          await stomp(PedalButton.clear);
          expect(chainEnabled[3], isTrue);
        });

        test('a SLOT binding flips one effect, leaving the chain flag '
            'alone (A9)', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.clear, target: slotB)]),
          );
          await stomp(PedalButton.clear);

          expect(trackChains[3]![1].enabled, isFalse);
          expect(
            trackChains[3]![0].enabled,
            isTrue,
            reason: 'slot a untouched',
          );
          expect(chainEnabled.containsKey(3), isFalse, reason: 'chain flag');
        });

        test('a slot binding survives an INSERT above it — positional churn '
            'never retargets (A9)', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.clear, target: slotB)]),
          );
          trackChains[3] = [
            BuiltInEffect(type: TrackEffectType.delay, slotId: 'new'),
            ...trackChains[3]!,
          ];
          await stomp(PedalButton.clear);

          final byId = {
            for (final fx in trackChains[3]!) fx.slotId: fx.enabled,
          };
          expect(byId['b'], isFalse, reason: 'the bound slot flipped');
          expect(byId['new'], isTrue, reason: 'the inserted one did not');
          expect(byId['a'], isTrue);
        });

        test('track bindings are per-bank (A3)', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.track1, bank: 1)]),
          );
          // Bank A: unbound, so track1 acts contextually on channel 0.
          await stomp(PedalButton.track1);
          expect(chainEnabled[0], isFalse);
          expect(chainEnabled.containsKey(3), isFalse);

          cubit.browseBank(1);
          await stomp(PedalButton.track1);
          expect(chainEnabled[3], isFalse, reason: 'bank B is bound');
        });
      });

      group('MODE and Bank are never remappable (B12)', () {
        test('the model refuses to hold a binding on either', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.mode), bind(PedalButton.bank)]),
          );
          expect(cubit.state.globalBindings.isEmpty, isTrue);
        });

        test(
          'MODE keeps its configured pair and Bank still switches banks',
          () async {
            await cubit.setGlobalBindings(
              PedalBindingSet([bind(PedalButton.mode), bind(PedalButton.bank)]),
            );

            await stomp(PedalButton.bank);
            expect(cubit.state.activeBank, 1);
            expect(chainEnabled.containsKey(3), isFalse);

            // MODE is the FX face's Exit (pen 10/03): a binding never
            // shadows it.
            await stomp(PedalButton.mode);
            expect(cubit.state.mode, InteractionMode.record);
          },
        );
      });

      group('bound transport switches in FX mode (#1229)', () {
        test(
          'Rec/Play, Stop and Undo keep their jobs: a binding on one is '
          'refused and the press does what it always did (FxPedals)',
          () async {
            await cubit.setGlobalBindings(
              PedalBindingSet([
                bind(PedalButton.recPlay),
                bind(PedalButton.stop),
                bind(PedalButton.undo),
              ]),
            );
            expect(cubit.state.bindings.isEmpty, isTrue);
            await stomp(PedalButton.stop);
            expect(chainEnabled.containsKey(3), isFalse, reason: 'no binding');
            expect(cubit.state.fxSwitches, isEmpty);
          },
        );

        test('a bound Clear lights for what its binding drives, and its '
            'face reads the same', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.clear)]),
          );
          await pumpEventQueue();
          // chain 3 starts enabled: the bound switch is lit; the transport
          // switches, which keep their jobs, are dark.
          expect(transport.lastFrame?.isOn(PedalButton.clear), isTrue);
          expect(transport.lastFrame?.isOn(PedalButton.stop), isFalse);
          expect(transport.lastFrame?.isOn(PedalButton.undo), isFalse);
          expect(cubit.state.fxSwitches[PedalButton.clear], (
            lit: true,
            stale: false,
            press: (on: true, sounds: true),
            hold: null,
          ));

          await stomp(PedalButton.clear);
          expect(chainEnabled[3], isFalse);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.clear), isFalse);
          expect(cubit.state.fxSwitches[PedalButton.clear], (
            lit: false,
            stale: false,
            press: (on: false, sounds: false),
            hold: null,
          ));
        });

        test('a stale binding is refused with one notice and lights '
            'nothing', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(
                PedalButton.clear,
                target: const FxChainTarget(
                  FxAddress(stage: FxStage.output, index: 9),
                ),
              ),
            ]),
          );
          await pumpEventQueue();
          expect(cubit.state.fxSwitches[PedalButton.clear], (
            lit: null,
            stale: true,
            press: null,
            hold: null,
          ));
          final before = cubit.state.footFxFailure;
          await stomp(PedalButton.clear);
          expect(cubit.state.footFxFailure, before + 1);
          expect(cubit.state.footFxRefusal, FootFxRefusal.unavailable);
          expect(transport.lastFrame?.isOn(PedalButton.clear), isFalse);
        });

        test('a refused write is reported as a failure', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.clear)]),
          );
          when(
            () => looper.setTrackChainEnabled(
              channel: 3,
              enabled: any(named: 'enabled'),
            ),
          ).thenReturn(EngineResult.notReady);
          final before = cubit.state.footFxFailure;
          await stomp(PedalButton.clear);
          expect(cubit.state.footFxFailure, before + 1);
          expect(cubit.state.footFxRefusal, FootFxRefusal.failed);
        });

        group('a chain held off for room', () {
          const address = FxAddress(stage: FxStage.track, index: 3);
          late bool held;
          late bool fits;

          setUp(() {
            held = true;
            fits = false;
            when(() => looper.fxChainHeld(address)).thenAnswer((_) => held);
            when(() => looper.fxHeldChainFits(address))
                .thenAnswer((_) => !held || fits);
            when(
              () => looper.setTrackChainEnabled(
                channel: 3,
                enabled: any(named: 'enabled'),
              ),
            ).thenAnswer((call) {
              final enabled = call.namedArguments[#enabled] as bool;
              if (enabled && held && !fits) return EngineResult.capacity;
              if (enabled) held = false;
              chainEnabled[3] = enabled;
              return EngineResult.ok;
            });
          });

          for (final (what, behavior) in [
            ('an unbound track switch', null),
            ('a bound toggle', BindingBehavior.toggle),
            ('a bound momentary', BindingBehavior.momentary),
          ]) {
            test('$what asks for on: refused without room, and never stored '
                'as off', () async {
              await cubit.setGlobalBindings(
                PedalBindingSet([
                  if (behavior != null)
                    bind(PedalButton.track4, bank: 0, behavior: behavior),
                ]),
              );
              final before = cubit.state.footFxFailure;
              await press(PedalButton.track4);
              await release(PedalButton.track4);
              expect(cubit.state.footFxFailure, before + 1);
              expect(cubit.state.footFxRefusal, FootFxRefusal.noRoom);
              expect(cubit.state.heldMomentary, isEmpty);

              // With room it comes back, and its own switch stays on.
              fits = true;
              await press(PedalButton.track4);
              await release(PedalButton.track4);
              expect(held, isFalse);
              expect(chainEnabled[3], isTrue);
              expect(cubit.state.footFxFailure, before + 1);
              verifyNever(
                () => looper.setTrackChainEnabled(channel: 3, enabled: false),
              );
            });
          }

          test(
            'its bound switch is dark and says a press turns it on',
            () async {
              await cubit.setGlobalBindings(
                PedalBindingSet([bind(PedalButton.clear)]),
              );
              await pumpEventQueue();
              expect(cubit.state.fxSwitches[PedalButton.clear], (
                lit: false,
                stale: false,
                press: (on: false, sounds: false),
                hold: null,
              ));
            },
          );
        });

        test('an on-screen contact runs a binding and a cancelled one '
            'still restores a held momentary', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(PedalButton.track1, bank: 0),
              bind(PedalButton.clear, behavior: BindingBehavior.momentary),
            ]),
          );
          final tap = Object();
          cubit
            ..footFxPressed(PedalButton.track1, tap)
            ..footFxReleased(PedalButton.track1, tap);
          await pumpEventQueue();
          expect(chainEnabled[3], isFalse, reason: 'the toggle ran');

          final held = Object();
          cubit.footFxPressed(PedalButton.clear, held);
          await pumpEventQueue();
          expect(chainEnabled[3], isTrue, reason: 'held on');
          expect(cubit.state.fxSwitches[PedalButton.clear], (
            lit: true,
            stale: false,
            press: (on: true, sounds: true),
            hold: null,
          ));
          cubit.footFxCancelled(PedalButton.clear, held);
          await pumpEventQueue();
          expect(chainEnabled[3], isFalse, reason: 'restored, never stranded');
          expect(cubit.state.fxSwitches[PedalButton.clear], (
            lit: false,
            stale: false,
            press: (on: false, sounds: false),
            hold: null,
          ));
        });

        test('accessible activation toggles, skips a momentary, pages Bank '
            'and exits by MODE', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(PedalButton.track1, bank: 0),
              bind(
                PedalButton.track2,
                bank: 0,
                behavior: BindingBehavior.momentary,
              ),
            ]),
          );
          cubit.activateFootFxPedal(PedalButton.track2);
          expect(chainEnabled.containsKey(3), isFalse);
          cubit.activateFootFxPedal(PedalButton.track1);
          expect(chainEnabled[3], isFalse);
          // An unbound track switch toggles its own chain.
          cubit.activateFootFxPedal(PedalButton.track3);
          expect(chainEnabled[2], isFalse);
          cubit.activateFootFxPedal(PedalButton.bank);
          expect(cubit.state.activeBank, 1);
          cubit.activateFootFxPedal(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.record);
          // Leaving FX puts the tracks' bank back.
          expect(cubit.state.activeBank, 0);
          // Outside FX mode it does nothing.
          cubit.activateFootFxPedal(PedalButton.bank);
          expect(cubit.state.activeBank, 0);
        });

        test('fxSwitches is empty outside FX mode', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.clear)]),
          );
          expect(cubit.state.fxSwitches, isNotEmpty);
          cubit.setMode(InteractionMode.record);
          expect(cubit.state.fxSwitches, isEmpty);
        });

        test('MODE exits on contact despite an attempted remap', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.mode)]),
          );
          await press(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.record);
          await Future<void>.delayed(const Duration(milliseconds: 850));
          await release(PedalButton.mode);
          expect(cubit.state.mode, InteractionMode.record);
          expect(performance.armedDirectory, isNull);
        });
      });

      group('momentary (B1)', () {
        Future<void> bindMomentary({FxBindingTarget target = chain3}) =>
            cubit.setGlobalBindings(
              PedalBindingSet([
                bind(
                  PedalButton.clear,
                  target: target,
                  behavior: BindingBehavior.momentary,
                ),
              ]),
            );

        for (final restoring in [false, true]) {
          test('close cancels and drains a pending binding '
              '${restoring ? 'release' : 'press'} confirmation', () async {
            chainEnabled[3] = false;
            await bindMomentary();
            if (restoring) await press(PedalButton.clear);
            final receipt = Completer<EngineResult>();
            bool Function()? cancelled;
            when(
              () => looper.settleFxRecipes(
                waitForCallback: true,
                cancelled: any(named: 'cancelled'),
              ),
            ).thenAnswer((call) {
              cancelled = call.namedArguments[#cancelled] as bool Function();
              return receipt.future;
            });
            if (restoring) {
              await release(PedalButton.clear);
            } else {
              await press(PedalButton.clear);
            }
            expect(cancelled, isNotNull);
            final closing = cubit.close();
            await pumpEventQueue();
            final closedBeforeReceipt = cubit.isClosed;
            final cancellationRequested = cancelled!();
            receipt.complete(EngineResult.notReady);
            await closing;
            await pumpEventQueue();
            expect(cancellationRequested, isTrue);
            expect(closedBeforeReceipt, isFalse);
            expect(cubit.isClosed, isTrue);
          });
        }

        test(
          'press enables and release restores what the press captured',
          () async {
            chainEnabled[3] = false; // starts bypassed
            await bindMomentary();

            await press(PedalButton.clear);
            expect(chainEnabled[3], isTrue, reason: 'held = enabled');

            await release(PedalButton.clear);
            expect(chainEnabled[3], isFalse, reason: 'restored to prior');
          },
        );

        test('a press over an ALREADY-enabled target restores it enabled — '
            'the release writes the captured state, not a blind off', () async {
          await bindMomentary();
          await press(PedalButton.clear);
          await release(PedalButton.clear);
          expect(cubit.state.mode, InteractionMode.fx);
          expect(chainEnabled[3] ?? true, isTrue);
        });

        test('last-writer-wins: a UI toggle mid-hold is overwritten by the '
            'release, which restores what THIS press saw', () async {
          chainEnabled[3] = false;
          await bindMomentary();

          await press(PedalButton.clear);
          // Another writer flips it while the foot is down.
          cubit.toggleTrackChain(3);
          expect(chainEnabled[3], isFalse);

          await release(PedalButton.clear);
          expect(chainEnabled[3], isFalse, reason: 'the capture won');
        });

        test('works on a slot target too', () async {
          await bindMomentary(target: slotB);
          trackChains[3] = [
            trackChains[3]![0],
            (trackChains[3]![1] as BuiltInEffect).copyWith(enabled: false),
          ];

          await press(PedalButton.clear);
          expect(trackChains[3]![1].enabled, isTrue);

          await release(PedalButton.clear);
          expect(trackChains[3]![1].enabled, isFalse);
        });

        group('no stuck momentary (flow SC-2) — every path that strands a '
            'press without its release restores at the ONE enforcement '
            'point', () {
          setUp(() async {
            chainEnabled[3] = false;
            await bindMomentary();
            await press(PedalButton.clear);
            expect(chainEnabled[3], isTrue, reason: 'held');
          });

          test('a MODE switch out of FX', () async {
            cubit.setMode(InteractionMode.record);
            expect(chainEnabled[3], isFalse);
          });

          test('a pedal disconnect — the release never arrives', () async {
            transport.hello();
            await pumpEventQueue();
            expect(chainEnabled[3], isTrue, reason: 'still held');
            // Releasing the link reports it disconnected at once — the same
            // status a board that went quiet reports after helloTimeout
            // (pinned in the package's own tests), without a real-time wait.
            await pedal.dispose();
            await pumpEventQueue();
            expect(chainEnabled[3], isFalse);
          });

          test('a session load', () async {
            sessions.sessionLoaded();
            expect(chainEnabled[3], isFalse);
            // The console's map stays in force (SEG-197).
            expect(cubit.state.bindings.isEmpty, isFalse);
          });

          test('a live edit from the assignment screen', () async {
            await cubit.setGlobalBindings(PedalBindingSet.empty);
            expect(chainEnabled[3], isFalse);
          });

          test('and a late release afterwards writes nothing more', () async {
            cubit.setMode(InteractionMode.record);
            chainEnabled.remove(3);
            await release(PedalButton.clear);
            expect(chainEnabled.containsKey(3), isFalse);
          });
        });

        test('a REPEATED press with no release between captures only ONCE — '
            'a dropped NoteOff must not let the release restore the state '
            'this binding itself enabled (B1)', () async {
          chainEnabled[3] = false;
          await bindMomentary();

          await press(PedalButton.clear);
          expect(chainEnabled[3], isTrue);
          await press(PedalButton.clear); // the NoteOff never arrived
          await release(PedalButton.clear);

          expect(
            chainEnabled[3],
            isFalse,
            reason: 'restores what the FIRST press captured',
          );
        });

        test('a bank change mid-hold still releases the pressed binding — '
            'the release is matched by BUTTON, not the live bank', () async {
          chainEnabled[3] = false;
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(
                PedalButton.track1,
                bank: 0,
                behavior: BindingBehavior.momentary,
              ),
            ]),
          );

          await press(PedalButton.track1);
          expect(chainEnabled[3], isTrue);

          cubit.browseBank(1); // foot still down
          await release(PedalButton.track1);
          expect(chainEnabled[3], isFalse);
        });
      });

      group('stale targets (R25)', () {
        test('a mid-song stomp on a stale binding is a NO-OP', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(
                PedalButton.recPlay,
                target: const FxChainTarget(
                  FxAddress(stage: FxStage.track, index: 7),
                ),
              ),
            ]),
          );
          await stomp(PedalButton.recPlay);

          expect(chainEnabled, isEmpty);
          verifyNever(
            () => looper.setTrackChainEnabled(
              channel: any(named: 'channel'),
              enabled: any(named: 'enabled'),
            ),
          );
        });

        test('a target string that no longer parses is a no-op, not a '
            'crash', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.recPlay, rawTarget: 'garbage')]),
          );
          await stomp(PedalButton.recPlay);
          expect(chainEnabled, isEmpty);
        });

        test('a slot deleted out from under a binding never falls back to '
            'the chain or to its old neighbour', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([bind(PedalButton.recPlay, target: slotB)]),
          );
          trackChains[3] = [trackChains[3]![0]]; // slot b deleted
          await stomp(PedalButton.recPlay);

          expect(trackChains[3]!.single.enabled, isTrue);
          expect(chainEnabled, isEmpty);
        });

        test('a stale MOMENTARY press captures nothing, so its release has '
            'nothing to restore', () async {
          await cubit.setGlobalBindings(
            PedalBindingSet([
              bind(
                PedalButton.recPlay,
                rawTarget: 'garbage',
                behavior: BindingBehavior.momentary,
              ),
            ]),
          );
          await press(PedalButton.recPlay);
          await release(PedalButton.recPlay);
          expect(chainEnabled, isEmpty);
        });
      });

      group('stompFor (the Signal chip source)', () {
        test('reports a HELD binding over an unheld one on the same chain — '
            'the held marker explains an enabled state no click can undo, so '
            'it must not be hidden by whichever binding sorts first', () async {
          chainEnabled[3] = false;
          await cubit.setGlobalBindings(
            PedalBindingSet([
              // recPlay sorts BEFORE track1, and is the unheld one.
              bind(PedalButton.recPlay),
              bind(
                PedalButton.track1,
                bank: 0,
                behavior: BindingBehavior.momentary,
              ),
            ]),
          );

          await press(PedalButton.track1);

          final stomp = cubit.state.stompFor(
            const FxAddress(stage: FxStage.track, index: 3),
          );
          expect(stomp?.held, isTrue);
          expect(stomp?.binding.key.button, PedalButton.track1);

          await release(PedalButton.track1);
          expect(
            cubit.state
                .stompFor(const FxAddress(stage: FxStage.track, index: 3))
                ?.held,
            isFalse,
          );
        });

        test('an unbound chain reports nothing', () {
          expect(
            cubit.state.stompFor(
              const FxAddress(stage: FxStage.track, index: 3),
            ),
            isNull,
          );
        });
      });

      test('the global set persists and reloads through settings', () async {
        final set = PedalBindingSet([
          bind(PedalButton.stop, behavior: BindingBehavior.momentary),
          bind(PedalButton.track2, bank: 1, target: slotB),
        ]);
        await cubit.setGlobalBindings(set);

        expect(
          PedalBindingSet.decode(await settings.loadPedalBindings() ?? ''),
          set,
        );

        final ownedFade = testFadeSettings();
        final reloaded = ControlCubit(
          sessions: SessionControls(),
          log: silentLog,
          fxPersistence: FxChainPersistence(looper: looper),
          looper: looper,
          mixSettings: testMixSettings(looper),
          pedal: pedal,
          settings: settings,
          performance: performance,
          fadeSettings: ownedFade,
          ownedValues: OwnedValuePort(
            looper: looper,
            clickVolume: FakeClickVolumeControl(),
            clickMode: FakeClickModeControl(),
            recordStart: FakeRecordStartControl(),
            decay: FakeDecayControl(),
            oneShot: FakeOneShotControl(),
            recordLength: FakeRecordLengthControl(),
            recordTiming: FakeRecordTimingControl(),
            fade: ownedFade,
          ),
          tunerSettings: TunerSettings(settings: settings),
        );
        addTearDown(reloaded.close);
        await reloaded.load();
        expect(reloaded.state.globalBindings, set);
      });
    });

    group('frame projection (frames out via PedalRepository)', () {
      test(
        'normal Undo lights while held; a take-locked press is ignored',
        () async {
          setEngine(_emptyTracks());
          transport.press(PedalButton.undo, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.undo), isTrue);
          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.undo), isFalse);

          takeIsLocked = true;
          transport.press(PedalButton.undo, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.undo), isFalse);
          transport.press(PedalButton.undo, down: false);
          await pumpEventQueue();
        },
      );

      test('every press lights its pedal in the frame the press itself '
          'pushes, MODE included, before any engine answer', () async {
        setEngine(_emptyTracks());
        await pumpEventQueue();
        for (final mode in [
          InteractionMode.record,
          InteractionMode.mute,
          InteractionMode.fx,
          InteractionMode.custom,
          InteractionMode.peel,
        ]) {
          cubit.setMode(mode);
          // MODE last: its press leaves the mode (on release, or on contact
          // in FX and Custom), and the held switch still shows first.
          for (final button in [
            PedalButton.undo,
            PedalButton.clear,
            PedalButton.track3,
            PedalButton.mode,
          ]) {
            transport.press(button, down: true);
            await pumpEventQueue();
            final held = transport.lastFrame!;
            transport.press(button, down: false);
            await pumpEventQueue();
            expect(held.isOn(button), isTrue, reason: '$mode $button');
            expect(held.colorFor(button), ledWhite, reason: '$mode $button');
          }
        }
        // MODE is always lit, red in Tracks; its press flashes white.
        cubit.setMode(InteractionMode.record);
        await pumpEventQueue();
        expect(transport.lastFrame!.colorFor(PedalButton.mode), ledRed);
        transport.press(PedalButton.mode, down: true);
        await pumpEventQueue();
        expect(transport.lastFrame!.colorFor(PedalButton.mode), ledWhite);
        transport.press(PedalButton.mode, down: false);
        await pumpEventQueue();
      });

      test('pushes an encoded frame to the pedal link', () async {
        transport.sent.clear();

        // Rec mode (default): the cursor track (0) is red; a playing
        // non-cursor track is off (green-for-playing is a Mute-mode concern).
        setEngine(
          _tracksWith(const [
            Track(), // track 0 (cursor) -> red indicator
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        await pumpEventQueue();

        expect(transport.sent, isNotEmpty);
        final frame = transport.lastFrame;
        expect(frame, isNotNull);
        expect(frame!.trackLeds[0], PedalTrackLed.red);
        expect(frame.trackLeds[1], PedalTrackLed.off);
      });

      test('logs a control press, and not an encoder turn', () async {
        setEngine(_tracksWith(const [Track()]));
        await pumpEventQueue();
        recordedLog.lines.clear();
        cubit.encoderTurned(-8);
        transport
          ..press(PedalButton.track1, down: true)
          ..press(PedalButton.track1, down: false);
        await pumpEventQueue();
        expect(recordedLog.lines, everyElement(startsWith('I control: ')));
        expect(recordedLog.lines, isNotEmpty);
        expect(
          recordedLog.lines.where((line) => line.contains('encoder')),
          isEmpty,
        );
      });

      test('an encoder turn pushes the new master gain in the frame', () async {
        setEngine(_tracksWith(const [Track()]));
        await pumpEventQueue();
        transport.sent.clear();

        // -8 detents at step 1/64 -> gain 0.875 (the pedal renders this).
        cubit.encoderTurned(-8);
        await pumpEventQueue();

        expect(transport.sent, isNotEmpty);
        final frame = transport.lastFrame;
        expect(frame, isNotNull);
        expect(frame!.masterGain, closeTo(0.875, 0.01));
      });

      test('a stored-intent change re-projects without a looper tick', () {
        setEngine(_emptyTracks());
        transport.sent.clear();

        cubit.selectTrack(3); // cursor moves -> the red LED must follow

        final frame = transport.lastFrame;
        expect(frame!.selectedTrack, 3);
        expect(frame.trackLeds[3], PedalTrackLed.red);
        expect(frame.trackLeds[0], PedalTrackLed.off);
      });

      test(
        'pushes the restored state on load(), before any LooperState '
        'streams (regression: a null _looperState left the LEDs dark)',
        () async {
          // NB: no setEngine() — this cubit never receives a streamed
          // LooperState; only the synchronous `looper.state` snapshot (an idle
          // empty set from the outer setUp) is available. Liveness after this
          // first push is the repository's (it answers hellos), so this is the
          // one push the cubit owes unprompted. Its own link and repository:
          // the shared one already holds this frame, and a repeat is dropped.
          final idleLink = FakePedalLink();
          final idlePedal = PedalRepository(idleLink);
          idleLink.hello();
          await pumpEventQueue();
          addTearDown(idlePedal.dispose);
          final ownedFade = testFadeSettings();
          final idle = ControlCubit(
            sessions: SessionControls(),
            log: silentLog,
            fxPersistence: FxChainPersistence(looper: looper),
            looper: looper,
            mixSettings: testMixSettings(looper),
            pedal: idlePedal,
            settings: settings,
            performance: performance,
            fadeSettings: ownedFade,
            ownedValues: OwnedValuePort(
              looper: looper,
              clickVolume: FakeClickVolumeControl(),
              clickMode: FakeClickModeControl(),
              recordStart: FakeRecordStartControl(),
              decay: FakeDecayControl(),
              oneShot: FakeOneShotControl(),
              recordLength: FakeRecordLengthControl(),
              recordTiming: FakeRecordTimingControl(),
              fade: ownedFade,
            ),
            tunerSettings: TunerSettings(settings: settings),
          );
          addTearDown(idle.close);
          expect(idleLink.lastFrame, isNull, reason: 'nothing before load()');
          await idle.load();
          expect(idleLink.lastFrame, isNotNull);
        },
      );

      test('Clear LED lights while the footswitch is held and darkens on '
          'release', () async {
        setEngine(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        );
        transport.sent.clear();

        // Press: the Clear LED bit is set.
        transport.press(PedalButton.clear, down: true);
        await pumpEventQueue();
        expect(transport.lastFrame?.clearFadeActive, isTrue);

        // Release (note-off): the bit clears again.
        transport.press(PedalButton.clear, down: false);
        await pumpEventQueue();
        expect(transport.lastFrame?.clearFadeActive, isFalse);
      });

      test(
        'Clear on an empty rig fades nothing but lights while held',
        () async {
          setEngine(_emptyTracks());
          transport.press(PedalButton.clear, down: true);
          await pumpEventQueue();
          expect(transport.lastFrame?.clearFadeActive, isFalse);
          expect(transport.lastFrame?.isOn(PedalButton.clear), isTrue);
          expect(transport.lastFrame?.colorFor(PedalButton.clear), ledWhite);
          transport.press(PedalButton.clear, down: false);
          await pumpEventQueue();
          expect(transport.lastFrame?.isOn(PedalButton.clear), isFalse);
        },
      );

      test(
        'global_color carries the ring activity color (recording = red)',
        () async {
          transport.sent.clear();
          setEngine(_tracksWith(const [Track(state: TrackState.recording)]));
          await pumpEventQueue();

          final frame = transport.lastFrame;
          expect(frame?.globalColor, GlobalColor.red);
        },
      );

      test('the pushed frame carries the per-track LED projection', () async {
        transport.sent.clear();
        setEngine(
          _tracksWith(const [
            Track(), // ch0 cursor by default -> red
            Track(channel: 1, state: TrackState.recording),
          ]),
        );
        await pumpEventQueue();

        final leds = transport.lastFrame?.trackLeds;
        expect(leds?[0], PedalTrackLed.red);
        expect(leds?[1], PedalTrackLed.red);
        expect(leds?[2], PedalTrackLed.off);

        cubit.selectTrack(2);
        await pumpEventQueue();
        expect(transport.lastFrame?.trackLeds[2], PedalTrackLed.red);
      });
    });
  });
}
