import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc/bloc.dart' show StateStreamable;
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/app_runtime.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart'
    show
        FxOwner,
        LaneSnapshot,
        MockAudioDecoder,
        MockAudioEngine,
        NativeStorageIo,
        TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import '../../companion/helpers/fake_companion_server.dart';
import '../../helpers/helpers.dart';
import '../../helpers/open_power.dart';

class _Sessions extends Mock implements SessionRepository;

class _ReadGateStore extends FakeKeyValueStore {
  Completer<String?>? midiRead;
  final midiReadEntered = Completer<void>();
  Completer<void>? fxWrite;
  final fxWriteEntered = Completer<void>();
  Completer<void>? bootWrite;
  final bootWriteEntered = Completer<void>();
  bool refuseFx = false;
  bool refuseFade = false;
  Completer<void>? fadeWrite;
  final fadeWriteEntered = Completer<void>();
  bool refuseMute = false;
  int fxWrites = 0;

  @override
  Future<void> setBool(String key, {required bool value}) async {
    await super.setBool(key, value: value);
    if (key == 'lane_mute.0.0' && refuseMute) {
      throw StateError('mute storage wrote then refused');
    }
  }

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'looper.fade_durations') {
      if (!fadeWriteEntered.isCompleted) fadeWriteEntered.complete();
      await fadeWrite?.future;
      await super.setString(key, value);
      if (refuseFade) throw StateError('Fade write then refusal');
    }
    if (key == 'all_tracks_fx_chain' && bootWrite != null) {
      if (!bootWriteEntered.isCompleted) bootWriteEntered.complete();
      await bootWrite!.future;
    }
    if (key == 'track_fx_chain.0') {
      fxWrites++;
      if (!fxWriteEntered.isCompleted) fxWriteEntered.complete();
      await fxWrite?.future;
      if (refuseFx) throw StateError('FX storage refused');
    }
    await super.setString(key, value);
  }

  @override
  Future<String?> getString(String key) {
    if (key == 'midi.configuration' && midiRead != null) {
      midiReadEntered.complete();
      return midiRead!.future;
    }
    return super.getString(key);
  }
}

const _named = PowerSnapshot(currentSessionName: 'set');

/// An installer that reports an install in progress while [installing].
class _Installer extends UnsupportedPlatformBackend {
  new({required this._halt});

  final Future<void> Function() _halt;
  bool installing = false;

  @override
  Future<void> powerOff() => _halt();

  @override
  Future<void> reboot() => _halt();

  @override
  bool get isSupported => true;

  @override
  Future<bool> installInProgress() async => installing;
}

void main() {
  late AppRuntime runtime;
  late FakeAudioEngine engine;
  late StreamController<void> ticks;
  late FakePedalLink link;
  late _Sessions sessions;
  late _ReadGateStore store;
  late LooperRepository repository;
  late SettingsRepository settings;
  late PerformanceRepository performance;
  late String exportsDirectory;
  late _CountingBacking backing;
  late StorageRepository storage;
  late _Installer installer;
  late FakeCompanionServer companionServer;
  late CompanionRepository companion;
  var closeFailureExpected = false;
  var halts = 0;

  setUp(() async {
    halts = 0;
    closeFailureExpected = false;
    engine = FakeAudioEngine();
    ticks = StreamController.broadcast(sync: true);
    addTearDown(ticks.close);
    repository = LooperRepository(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    store = _ReadGateStore();
    settings = SettingsRepository(store: store);
    final controllers = ControllerRepository(sources: const []);
    final midi = MidiDeviceRepository(
      captures: null,
      loadSavedDevice: settings.loadMidiDevice,
      saveSavedDevice: settings.saveMidiDevice,
    );
    link = FakePedalLink();
    final pedal = PedalRepository(link);
    link.hello();
    await pumpEventQueue();
    sessions = _Sessions();
    when(() => sessions.controls).thenReturn(SessionControls());
    when(() => sessions.bundlePathOf(any())).thenAnswer((_) async => '/test');
    when(sessions.listSessions).thenAnswer((_) async => []);
    when(sessions.newSessionId).thenAnswer((_) async => 'new');
    when(sessions.stopAudition).thenReturn(EngineResult.ok);
    registerFallbackValue(const SessionChains());
    registerFallbackValue(const SessionSettings());
    when(
      () => sessions.fingerprint(
        settings: any(named: 'settings'),
        chains: any(named: 'chains'),
      ),
    ).thenReturn('fp');
    when(
      () => sessions.editsFingerprint(
        settings: any(named: 'settings'),
        stopMuted: any(named: 'stopMuted'),
        chains: any(named: 'chains'),
      ),
    ).thenReturn('fp');
    when(() => sessions.releaseSessionId(any())).thenAnswer((_) async {});
    exportsDirectory = '.';
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => exportsDirectory,
    );
    addTearDown(performance.dispose);
    companionServer = FakeCompanionServer();
    companion = companionRepository(
      server: companionServer,
      settings: await companionSettings(
        devices: [pairedDevice('a', name: 'Tablet')],
      ),
    );
    runtime = AppRuntime(
      companion: (repository: companion, fxCatalogue: TestFxCatalogue()),
      guards: GuardRegistry(),
      repository: repository,
      settings: settings,
      mix: testMixSettings(repository, settings: settings),
      controllers: controllers,
      midiDevices: midi,
      pedal: pedal,
      performance: performance,
      sessions: sessions,
      storage: storage = StorageRepository(
        guards: GuardRegistry(),
        client: const UnsupportedUsbStorageClient(),
        exportsRoot: () async => '.',
        volumeSpace: performance.volumeSpace,
        storageIo: const NativeStorageIo(),
      ),
      backing: backing = _CountingBacking(),
      updates: UpdateRepository(
        backend: installer = _Installer(halt: () async => halts++),
      ),
    );
    addTearDown(() async {
      if (closeFailureExpected) {
        await expectLater(runtime.close(), throwsStateError);
      } else {
        await runtime.close();
      }
      await pedal.dispose();
      await midi.dispose();
      await controllers.dispose();
      await repository.dispose();
    });
  });

  group('phones and tablets', () {
    test('are let in only by startCompanion', () async {
      await runtime.start();
      await pumpEventQueue();
      expect(companionServer.binds, 0);

      runtime.startCompanion();
      await pumpEventQueue();
      expect(companionServer.openPort, isNotNull);
    });

    test('stay out of a runtime that closed first', () async {
      await runtime.close();
      runtime.startCompanion();
      await pumpEventQueue();

      expect(companionServer.binds, 0);
    });

    test('change nothing once the last save runs', () async {
      await runtime.start();
      runtime.startCompanion();
      await pumpEventQueue();
      final connection = companionServer.connect('a');
      final greeted = Completer<int>();
      final answered = Completer<CommandAnswer>();
      connection.onMessage = (message) {
        if (message case Snapshot(:final revision)) greeted.complete(revision);
        if (message case Result(:final answer)) answered.complete(answer);
      };
      final revision = await greeted.future;

      final saved = Completer<void>();
      runtime.power.shutDown(const PowerSnapshot(), save: () => saved.future);
      connection.say(
        Do(
          id: 1,
          revision: revision,
          at: Timeline.now,
          command: const SetTempo(96),
        ),
      );

      expect(
        await answered.future,
        const CommandAnswer.refused(CommandReason.notReady),
      );
    });

    test('hear that the console shuts down before a cubit closes', () async {
      await runtime.start();
      runtime.startCompanion();
      await pumpEventQueue();
      final connection = companionServer.connect('a');
      final order = <String>[];
      final greeted = Completer<void>();
      connection.onMessage = (message) {
        if (message is Snapshot) greeted.complete();
        if (message is ServerBye) order.add(message.reason.name);
      };
      await greeted.future;
      for (final cubit in <StateStreamable<Object?>>[
        runtime.power,
        runtime.session,
        runtime.control,
        runtime.looper,
        runtime.tracks,
        runtime.inputs,
        runtime.storage,
      ]) {
        cubit.stream.listen(null, onDone: () => order.add('a cubit closed'));
      }

      await runtime.close();

      expect(order.first, ByeReason.shuttingDown.name);
      expect(order, hasLength(8));
      expect(companionServer.openPort, isNull);
    });
  });

  test("a pedal or MIDI arm records the rig's chains and the player's "
      'track names (#1799)', () async {
    await runtime.start();
    final directory = await Directory.systemTemp.createTemp('names-');
    exportsDirectory = directory.path;
    addTearDown(() => directory.delete(recursive: true));
    // Track 0 with one lane, so the arm snapshot records it.
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      tracks: [
        const TrackSnapshot(
          state: le.TrackState.stopped,
          volume: 1,
          muted: false,
          lengthFrames: 0,
          undoDepth: 0,
          rms: 0,
          peak: 0,
          lanes: [
            LaneSnapshot(
              inputChannel: 0,
              outputMask: 1,
              volume: 1,
              muted: false,
              lengthFrames: 0,
              rms: 0,
              peak: 0,
            ),
          ],
        ),
        ...engine.nextSnapshot.tracks.skip(1),
      ],
    );
    await runtime.tracks.rename(0, 'Rhythm');

    final armed = performance.captureStatus.firstWhere(
      (s) => s == PerformanceCaptureStatus.armed,
    );
    final recorder = PerformanceRecorderCubit(
      performance: performance,
      currentChains: runtime.currentChains,
      currentNames: runtime.currentNames,
    );
    addTearDown(recorder.close);
    final toggles = answerPerformanceToggles(runtime.control, recorder);
    addTearDown(toggles.cancel);
    runtime.control.togglePerformanceRecord();
    await armed;

    final snapshot = PerformanceArmSnapshot.fromJson(
      jsonDecode(
        File('${performance.armedDirectory}/arm-snapshot.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>,
    );
    // The rig's limiter: the looper's is on, an empty rig's is off.
    expect(snapshot.limiterEnabled, repository.limiterEnabled);
    expect(snapshot.limiterEnabled, isTrue);
    expect(snapshot.tracks.firstWhere((t) => t.channel == 0).name, 'Rhythm');
    // Input names come from `runtime.inputs` the same way; they key off an
    // open device this harness never reports (performance_names_test).
    await performance.disarm();
  });

  test('a control assigned Save session or New session reaches the session '
      'cubit: Save saves, New session starts a new session (#1910)', () async {
    await runtime.start();
    when(() => sessions.nextAutomaticName(any()))
        .thenAnswer((_) async => 'New session 1');
    await runtime.control.setPedalSetup(
      const PedalSetup()
          .withCustom(
            PedalButton.track1,
            bank: 0,
            pair: const ControlGesturePair(
              press: CommandAction(ControlCommand.saveSession),
            ),
          )
          .withCustom(
            PedalButton.track2,
            bank: 0,
            pair: const ControlGesturePair(
              press: CommandAction(ControlCommand.newLoop),
            ),
          ),
    );
    runtime.control.setMode(InteractionMode.custom);
    await pumpEventQueue();

    // Save, with no open session: the next automatic name is asked for,
    // and nothing a New session does first happens.
    runtime.control.activateFootCustomPedal(PedalButton.track1);
    await pumpEventQueue();
    verify(() => sessions.nextAutomaticName(any())).called(1);
    verifyNever(sessions.stopAudition);

    // New session: its first step, ending a Library preview.
    runtime.control.activateFootCustomPedal(PedalButton.track2);
    await pumpEventQueue();
    verify(sessions.stopAudition).called(1);
  });

  test('the Sessions face reaches the session cubit: entering re-lists the '
      'catalogue, a tap on a track switch opens nothing, and its Hold opens '
      'its session (#1910, #1921)', () async {
    await runtime.start();
    clearInteractions(sessions);
    runtime.control
      ..setSessionCatalogue(
        const FootSessionCatalogue(
          sessions: [
            FootSessionEntry(id: 'a', name: 'A'),
            FootSessionEntry(id: 'b', name: 'B'),
          ],
        ),
      )
      ..setMode(InteractionMode.sessions);
    await pumpEventQueue();
    verify(sessions.listSessions).called(1);

    // A tap previews: the session layer is not asked for anything.
    runtime.control.activateFootSessionsPedal(PedalButton.track2);
    await pumpEventQueue();
    verifyNever(() => sessions.bundlePathOf(any()));

    runtime.control.activateFootSessionsPedal(PedalButton.track2, hold: true);
    await pumpEventQueue();
    // An Open's first step: it reads the target's bundle.
    verify(() => sessions.bundlePathOf('b')).called(1);
  });

  test('start takes the session baseline, so a fresh rig edited later is '
      'kept on Open', () async {
    await runtime.start();
    // The rig changes after boot: an effect, say.
    when(
      () => sessions.fingerprint(
        settings: any(named: 'settings'),
        chains: any(named: 'chains'),
      ),
    ).thenReturn('edited');
    when(
      () => sessions.editsFingerprint(
        settings: any(named: 'settings'),
        stopMuted: any(named: 'stopMuted'),
        chains: any(named: 'chains'),
      ),
    ).thenReturn('edited');
    when(() => sessions.nextAutomaticName(any()))
        .thenAnswer((_) async => 'New session 1');
    when(() => sessions.releaseSessionId(any())).thenAnswer((_) async {});
    when(
      () => sessions.save(
        any(),
        chains: any(named: 'chains'),
        settings: any(named: 'settings'),
        name: any(named: 'name'),
        captureStillValid: any(named: 'captureStillValid'),
      ),
    ).thenAnswer(
      (_) async => const Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 0,
        tracks: [],
      ),
    );
    // The target is read first and must pass (an Open the target refuses
    // keeps the rig as it is, #1178 Part 5 lows); an empty one, so only the
    // preservation is under test.
    when(() => sessions.open(any(), liveSettings: any(named: 'liveSettings')))
        .thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: const <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );

    await runtime.session.open('Incoming');

    verify(
      () => sessions.save(
        any(),
        chains: any(named: 'chains'),
        settings: any(named: 'settings'),
        name: 'New session 1',
        captureStillValid: any(named: 'captureStillValid'),
      ),
    ).called(1);
  });

  test("a Save writes the tracks' names, an Open brings the session's, and "
      "one from an older schema is offered the console's old ones, not the "
      "open session's (SEG-252)", () async {
    await runtime.start();
    await store.setString('track_name.2', 'Old console name');
    when(() => sessions.nextAutomaticName(any()))
        .thenAnswer((_) async => 'New session 1');
    when(
      () => sessions.save(
        any(),
        chains: any(named: 'chains'),
        settings: any(named: 'settings'),
        name: any(named: 'name'),
        captureStillValid: any(named: 'captureStillValid'),
      ),
    ).thenAnswer(
      (_) async => const Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 0,
        tracks: [],
      ),
    );
    await runtime.tracks.rename(0, 'Rhythm');

    await runtime.session.save();

    final saved =
        verify(
              () => sessions.save(
                any(),
                chains: any(named: 'chains'),
                settings: captureAny(named: 'settings'),
                name: any(named: 'name'),
                captureStillValid: any(named: 'captureStillValid'),
              ),
            ).captured.single
            as SessionSettings;
    expect(saved.trackNames, {0: 'Rhythm'});

    when(() => sessions.open(any(), liveSettings: any(named: 'liveSettings')))
        .thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
                trackNames: {1: 'Bass'},
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: const <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );

    await runtime.session.open('Incoming');

    expect(runtime.session.state.outcome, SessionOutcome.loaded);
    expect(runtime.tracks.state.given, {1: 'Bass'});
    expect(await settings.loadTrackNames(), {1: 'Bass'});
    final live =
        verify(
              () => sessions.open(
                any(),
                liveSettings: captureAny(named: 'liveSettings'),
              ),
            ).captured.single
            as Future<SessionSettings> Function();
    expect((await live()).trackNames, {2: 'Old console name'});
  });

  Future<(Future<void>, Completer<SessionBundle>)> holdSessionRead() async {
    final entered = Completer<void>();
    final read = Completer<SessionBundle>();
    when(() => sessions.open(any(), liveSettings: any(named: 'liveSettings')))
        .thenAnswer(
          _opened((_) {
            entered.complete();
            return read.future;
          }),
        );
    final loading = runtime.session.open('Incoming');
    await entered.future;
    return (loading, read);
  }

  void finishRead(Completer<SessionBundle> read) => read.complete((
    session: const Session(
      sampleRate: 48000,
      channels: 1,
      baseLengthFrames: 0,
      tracks: [],
    ),
    heardStems: const <(int, int), List<RecordedAudio>>{},
    laneStems: <(int, int), List<RecordedAudio>>{},
  ));

  test('a track renamed while another session opens is not renamed in that '
      'session (SEG-252)', () async {
    await runtime.start();
    final (loading, read) = await holdSessionRead();
    final renaming = runtime.tracks.rename(0, 'Late');
    await pumpEventQueue();
    expect(runtime.tracks.state.given, isEmpty);

    finishRead(read);
    await loading;
    await renaming;

    expect(runtime.session.state.outcome, SessionOutcome.loaded);
    expect(runtime.tracks.state.given, isEmpty);
  });

  group('the control and the session share the session controls', () {
    const allTracks = FxChainTarget(FxAddress(stage: FxStage.allTracks));
    const key = PedalBindingKey(button: PedalButton.track1, bank: 0);

    void stubSave() {
      when(() => sessions.nextAutomaticName(any()))
          .thenAnswer((_) async => 'New session 1');
      when(
        () => sessions.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).thenAnswer(
        (_) async => const Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 0,
          tracks: [],
        ),
      );
    }

    test('a load and the release of a held momentary reach the control '
        'before the session reports it loaded, and the console keeps its '
        'pedal map (SEG-197)', () async {
      await runtime.start();
      final console = PedalBindingSet([
        PedalBinding(
          key: key,
          target: allTracks.canonicalString(),
          behavior: BindingBehavior.momentary,
        ),
      ]);
      await runtime.control.setGlobalBindings(console);
      runtime.control.setMode(InteractionMode.fx);
      // A momentary turns its target on while held, so it starts off.
      repository.setAllTracksChainEnabled(enabled: false);
      link.press(PedalButton.track1, down: true);
      await pumpEventQueue();
      expect(runtime.control.state.heldMomentary, {key});
      expect(repository.bindingEnabled(allTracks), isTrue);

      when(() => sessions.open(any(), liveSettings: any(named: 'liveSettings')))
          .thenAnswer(
            _opened(
              (_) async => (
                session: const Session(
                  sampleRate: 48000,
                  channels: 1,
                  baseLengthFrames: 0,
                  tracks: [],
                ),
                heardStems: const <(int, int), List<RecordedAudio>>{},
                laneStems: <(int, int), List<RecordedAudio>>{},
              ),
            ),
          );
      final events = <String>[];
      final outgoing = repository.sessionRevision;
      // The session reports a load with its outcome, after the boot that
      // follows the apply.
      String loaded() =>
          runtime.session.state.outcome == SessionOutcome.loaded ? 'yes' : 'no';
      // Following after the control cubit, so each runs right after the
      // control's own follower, inside the session cubit's send.
      addTearDown(
        sessions.controls.follow(
          release: () {
            final restored = repository.bindingEnabled(allTracks) == false;
            final rig = repository.sessionRevision == outgoing
                ? 'outgoing'
                : 'new';
            events.add(
              'release: restored $restored on the $rig rig, '
              'loaded ${loaded()}',
            );
          },
          loaded: () {
            final held = runtime.control.state.heldMomentary.isEmpty
                ? 'none'
                : 'some';
            events.add('session loaded: held $held, loaded ${loaded()}');
          },
        ),
      );

      await runtime.session.open('Incoming');

      expect(events, [
        'release: restored true on the outgoing rig, loaded no',
        'session loaded: held none, loaded no',
      ]);
      expect(runtime.session.state.outcome, SessionOutcome.loaded);
      expect(runtime.control.state.bindings, console);
    });

    test('the four session commands reach the session cubit', () async {
      await runtime.start();
      stubSave();
      final controls = sessions.controls;
      clearInteractions(sessions);

      controls.command(const RefreshSessionsCommand());
      await pumpEventQueue();
      verify(sessions.listSessions).called(1);

      controls.command(const SaveSessionCommand());
      await pumpEventQueue();
      verify(() => sessions.nextAutomaticName(any())).called(1);
      verifyNever(sessions.stopAudition);

      // A New session's first step ends a Library preview.
      controls.command(const NewSessionCommand());
      await pumpEventQueue();
      verify(sessions.stopAudition).called(1);

      // An Open's first step reads the target's bundle.
      controls.command(const OpenSessionCommand('b'));
      await pumpEventQueue();
      verify(() => sessions.bundlePathOf('b')).called(1);
    });

    test('closing both cubits stops them following', () async {
      await runtime.start();
      stubSave();
      final controls = sessions.controls;
      await runtime.control.close();
      await runtime.session.close();
      clearInteractions(sessions);

      // A closed cubit that still followed would throw on emit, or start
      // the command's first step.
      controls
        ..sessionLoaded()
        ..releaseHeld()
        ..command(const RefreshSessionsCommand())
        ..command(const SaveSessionCommand())
        ..command(const NewSessionCommand())
        ..command(const OpenSessionCommand('b'));
      await pumpEventQueue();

      verifyNever(sessions.listSessions);
      verifyNever(() => sessions.nextAutomaticName(any()));
      verifyNever(sessions.stopAudition);
      verifyNever(() => sessions.bundlePathOf(any()));
    });
  });

  group('Fade duration Session composition', () {
    test(
      'retains incoming setup through boot write failure and explicit Retry',
      () async {
        await runtime.start();
        await runtime.fade.setUnit(FadeUnit.seconds);
        await runtime.fade.setDefault(6000);
        await runtime.fade.setOverride(0, 6000);
        engine.nextSnapshot = engine.nextSnapshot.copyWith(
          sampleRate: 48000,
          isRunning: true,
          devicePresent: true,
        );
        when(
          () => sessions.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 128,
                tracks: [
                  SessionTrack(
                    channel: 0,
                    multiple: 1,
                    lengthFrames: 128,
                    fadeAmount: .25,
                    reversed: false,
                    lanes: [
                      SessionLane(
                        lane: 0,
                        volume: 1,
                        muted: false,
                        outputMask: 1,
                        inputChannel: 0,
                        layers: [SessionLayer(file: 'track0.wav')],
                        history: TrackHistory.none,
                      ),
                    ],
                  ),
                  SessionTrack(
                    channel: 1,
                    multiple: 1,
                    lengthFrames: 128,
                    fadeAmount: 0,
                    reversed: false,
                    lanes: [
                      SessionLane(
                        lane: 0,
                        volume: 1,
                        muted: false,
                        outputMask: 1,
                        inputChannel: 0,
                        layers: [SessionLayer(file: 'track1.wav')],
                        history: TrackHistory.none,
                      ),
                    ],
                  ),
                ],
                defaultFadeDurationMs: 12000,
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{
                (0, 0): [
                  RecordedSamples(Float32List(128)..fillRange(0, 128, .5)),
                ],
                (1, 0): [
                  RecordedSamples(Float32List(128)..fillRange(0, 128, .5)),
                ],
              },
            ),
          ),
        );
        store.refuseFade = true;
        await runtime.session.open('Incoming');
        expect(runtime.session.state.bootRecoveryRequired, isTrue);
        expect(repository.sessionBootRecoveryRequired, isTrue);
        // This fake's snapshot is scripted independently of stop(). Publish the
        // stopped device observation while retaining the accepted material.
        engine.nextSnapshot = engine.nextSnapshot.copyWith(
          isRunning: false,
          devicePresent: false,
        );
        expect(repository.play(), EngineResult.notReady);
        expect(repository.state.tracks.take(2).map((t) => t.fade.amount), [
          .25,
          0,
        ]);
        expect(
          repository.state.tracks.take(2).map((t) => t.state),
          everyElement(TrackState.stopped),
        );
        await expectLater(runtime.fade.setDefault(2000), throwsStateError);
        expect(await runtime.fade.recover(), isFalse);
        await runtime.session.retryLoadedSession();
        expect(runtime.session.state.bootRecoveryRequired, isTrue);
        store.refuseFade = false;
        await runtime.session.retryLoadedSession();
        expect(runtime.session.state.outcome, SessionOutcome.loaded);
        expect(repository.sessionBootRecoveryRequired, isFalse);
        expect(
          runtime.fade.confirmed,
          FadeDurations(unit: FadeUnit.seconds, defaultMs: 12000),
        );
        expect(await runtime.fade.recover(), isTrue);
        expect(runtime.fade.confirmed.overrides, isEmpty);
        expect(repository.state.tracks.take(2).map((t) => t.fade.amount), [
          .25,
          0,
        ]);
        expect(
          repository.state.tracks.take(2).map((t) => t.state),
          everyElement(TrackState.stopped),
        );
      },
    );

    test('real Session save waits for an admitted duration edit and captures '
        'it', () async {
      await runtime.start();
      registerFallbackValue(const SessionChains());
      registerFallbackValue(const SessionSettings());
      SessionSettings? saved;
      when(
        () => sessions.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).thenAnswer((call) async {
        saved = call.namedArguments[#settings] as SessionSettings;
        return const Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 0,
          tracks: [],
        );
      });
      await runtime.fade.setUnit(FadeUnit.seconds);
      store.fadeWrite = Completer<void>();
      final edit = runtime.fade.setOverride(7, 4000);
      await store.fadeWriteEntered.future;
      final save = runtime.session.saveAs('durations');
      // Fade edits queue behind Session exclusion like every owned family;
      // the Mixer still refuses its own edits there.
      expect(
        (await runtime.mix.setTrackVolume(.3)).status,
        MixSettingsStatus.superseded,
      );
      expect(saved, isNull);
      store.fadeWrite!.complete();
      await edit;
      await save;
      expect(runtime.session.state.outcome, SessionOutcome.savedAs);
      expect(saved!.defaultFadeDurationMs, 4000);
      expect(saved!.trackFadeDurationOverrides, {7: 4000});
    });

    for (final amount in [null, double.nan, -.1, 1.1]) {
      test('invalid incoming vector ($amount) fails before disarm '
          'or stored setup changes', () async {
        await runtime.start();
        await runtime.fade.setUnit(FadeUnit.seconds);
        await runtime.fade.setDefault(6000);
        final oldRevision = repository.sessionRevision;
        final oldBytes = store.values['looper.fade_durations'];
        final directory = await Directory.systemTemp.createTemp(
          'fade-preflight-',
        );
        exportsDirectory = directory.path;
        addTearDown(() => directory.delete(recursive: true));
        engine.publishPerfCommands = true;
        expect(await performance.arm(), EngineResult.ok);
        final capture = performance.armedDirectory;
        expect(capture, isNotNull);
        expect(engine.snapshot().isPerfArmed, isTrue);
        final disarms = engine.perfDisarmCalls;
        when(
          () => sessions.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [
                  if (amount != null)
                    SessionTrack(
                      channel: 0,
                      multiple: 1,
                      lengthFrames: 128,
                      fadeAmount: amount,
                      reversed: false,
                      lanes: const [],
                    ),
                ],
                defaultFadeDurationMs: amount == null ? 501 : 4000,
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        await runtime.session.open('invalid');
        expect(runtime.session.state.status, SessionStatus.failure);
        expect(repository.sessionRevision, oldRevision);
        expect(engine.perfDisarmCalls, disarms);
        expect(engine.snapshot().isPerfArmed, isTrue);
        expect(performance.armedDirectory, capture);
        expect(store.values['looper.fade_durations'], oldBytes);
        expect(runtime.fade.confirmed.defaultMs, 6000);
        expect(runtime.fxPersistence.sessionTransitionActive, isFalse);
      });
    }
  });

  test('an engine restart refreshes the backing, so its file reloads when '
      'the interface comes back (#1200 review of P5, M1)', () async {
    await pumpEventQueue();
    final before = backing.refreshes;
    repository.stopEngine();
    await pumpEventQueue();
    repository.startEngine(const EngineConfig());
    await pumpEventQueue();
    expect(backing.refreshes, greaterThan(before));
    final settled = backing.refreshes;
    // Nothing else moves it: an ordinary state change refreshes nothing.
    repository.setMasterGain(0.5);
    await pumpEventQueue();
    expect(backing.refreshes, settled);
  });

  test('a session whose boot settings failed shows its track names, and Retry '
      'keeps a rename made in between (SEG-252)', () async {
    await runtime.start();
    await runtime.tracks.rename(0, 'Outgoing');
    when(() => sessions.open(any(), liveSettings: any(named: 'liveSettings')))
        .thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
                trackNames: {1: 'Bass'},
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: const <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
    final write = store.bootWrite = Completer<void>();
    final loading = runtime.session.open('Incoming');
    await store.bootWriteEntered.future;
    write.completeError(StateError('boot write refused'));
    await loading;
    expect(runtime.session.state.bootRecoveryRequired, isTrue);
    expect(runtime.tracks.state.given, {1: 'Bass'});

    await runtime.tracks.rename(2, 'Keys');
    store.bootWrite = null;
    await runtime.session.retryLoadedSession();

    expect(runtime.session.state.outcome, SessionOutcome.loaded);
    expect(runtime.tracks.state.given, {1: 'Bass', 2: 'Keys'});
    expect(await settings.loadTrackNames(), {1: 'Bass', 2: 'Keys'});
  });

  test('stopped Session stays reserved through the real boot write', () async {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      isRunning: true,
      devicePresent: true,
      sampleRate: 48000,
    );
    await runtime.start();
    store.bootWrite = Completer<void>();
    addTearDown(() {
      if (!store.bootWrite!.isCompleted) store.bootWrite!.complete();
    });
    when(
      () => sessions.open(any(), liveSettings: any(named: 'liveSettings')),
    ).thenAnswer(
      _opened(
        (_) async => (
          session: const Session(
            sampleRate: 48000,
            channels: 1,
            baseLengthFrames: 128,
            tracks: [
              SessionTrack(
                fadeAmount: 1,
                reversed: false,
                channel: 0,
                multiple: 1,
                lengthFrames: 128,
                lanes: [
                  SessionLane(
                    lane: 0,
                    volume: .4,
                    muted: false,
                    outputMask: 1,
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
            (0, 0): [RecordedSamples(Float32List(128)..fillRange(0, 128, .5))],
          },
        ),
      ),
    );
    final loading = runtime.session.open('Incoming');
    await store.bootWriteEntered.future;
    expect(repository.state.tracks[0].state, TrackState.stopped);
    final before = (
      engine.playCalls,
      engine.recordCalls,
      engine.undoCalls,
      engine.redoCalls,
    );
    runtime.looper
      ..add(const LooperPlayPressed(0))
      ..add(const LooperRecordPressed(0))
      ..add(const LooperUndoPressed(0))
      ..add(const LooperRedoPressed(0));
    expect(repository.play(), EngineResult.notReady);
    expect(repository.undo(), EngineResult.notReady);
    expect(repository.redo(), EngineResult.notReady);
    await pumpEventQueue();
    expect((
      engine.playCalls,
      engine.recordCalls,
      engine.undoCalls,
      engine.redoCalls,
    ), before);
    expect(repository.state.tracks[0].state, TrackState.stopped);
    store.bootWrite!.complete();
    await loading;
    expect(runtime.session.state.outcome, SessionOutcome.loaded);
    expect(repository.sessionBootRecoveryRequired, isFalse);
    expect(repository.state.tracks[0].state, TrackState.stopped);
    runtime.looper.add(const LooperPlayPressed(0));
    await pumpEventQueue();
    expect(engine.playCalls, before.$1 + 1);
  });

  test(
    'close drains session before its controls and refuses encoder edits',
    () async {
      await runtime.start();
      final (loading, read) = await holdSessionRead();
      final gain = engine.lastMasterGain;
      var closed = false;
      final closing = runtime.close().then((_) => closed = true);
      final secondClose = runtime.close();
      runtime.control.encoderTurned(-16);
      await pumpEventQueue();
      final gainWhileDraining = engine.lastMasterGain;
      final closedWhileDraining = closed;
      final controlClosedWhileDraining = runtime.control.isClosed;
      finishRead(read);
      await loading;
      await closing;
      await secondClose;
      expect(gainWhileDraining, gain);
      expect(closedWhileDraining, isFalse);
      expect(controlClosedWhileDraining, isFalse);
      expect(runtime.session.state.outcome, SessionOutcome.loaded);
      expect(runtime.session.state.bootRecoveryRequired, isFalse);
      expect(runtime.control.isClosed, isTrue);
    },
  );

  group('power', () {
    test('a storage write held at the press refuses it', () async {
      await runtime.start();
      final lease = storage.acquire(
        const InternalDestination(),
        WritePurpose.copy,
      );
      addTearDown(lease.release);
      runtime.power.open(_named);
      expect(runtime.power.state.phase, PowerPhase.refuse);
      expect(runtime.power.state.refusal, PowerRefusal.transfer);
    });

    test('stops the tracks, the backing track and a Library preview before '
        'the session is saved', () async {
      await runtime.start();
      final before = engine.stopTrackCalls;
      late (int, int) atSave;
      runtime.power
        ..open(_named)
        ..shutDown(
          _named,
          save: () async =>
              atSave = (engine.stopTrackCalls - before, backing.stops),
        );
      await pumpEventQueue();
      expect(atSave, (repository.state.tracks.length, 1));
      verify(sessions.stopAudition).called(1);
    });

    test('a song that waits for the loops to stop does not open as they stop '
        'to shut down (SEG-309)', () async {
      when(sessions.readSetlists).thenAnswer(
        (_) async => const SavedSetlists(
          setlists: [
            Setlist(
              id: 'setlist-1',
              name: 'Gig',
              songs: [
                SetlistSong(session: 'a'),
                SetlistSong(session: 'b'),
              ],
            ),
          ],
          playing: SetlistPosition(setlist: 'setlist-1', song: 'a'),
        ),
      );
      clearInteractions(sessions);
      await runtime.start();
      // The stage names the next song from the start.
      verify(sessions.listSessions).called(1);

      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: [
          const TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          ),
        ],
      );
      ticks.add(null);
      await pumpEventQueue();
      sessions.controls.setlistCommand(const NextSongCommand());
      expect(runtime.setlists.state.waiting, 'b');

      late SessionId? atSave;
      runtime.power
        ..open(_named)
        ..shutDown(
          _named,
          save: () async => atSave = runtime.setlists.state.waiting,
        );
      await pumpEventQueue();
      expect(atSave, isNull);
      expect(runtime.setlists.state.opening, isNull);
      expect(runtime.setlists.state.now, 'a');
    });

    test('an install the installer reports refuses the shutdown once the '
        'session is saved', () async {
      await runtime.start();
      installer.installing = true;
      runtime.power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await pumpEventQueue();
      expect(runtime.power.state.phase, PowerPhase.refuse);
      expect(runtime.power.state.refusal, PowerRefusal.update);
      expect(halts, 0);
    });

    test('a storage write held after the save holds the shutdown until it '
        'is released', () async {
      await runtime.start();
      HeldLease? lease;
      runtime.power
        ..open(_named)
        // The copy starts while the session is being written.
        ..shutDown(
          _named,
          save: () async => lease = storage.acquire(
            const InternalDestination(),
            WritePurpose.copy,
          ),
        );
      await pumpEventQueue();
      expect(runtime.power.state.phase, PowerPhase.saving);
      expect(runtime.power.state.step, PowerStep.finishOnDisk);
      lease!.release();
      await pumpEventQueue();
      expect(runtime.power.state.phase, PowerPhase.goodbye);
    });
  });

  test(
    'close cancels a pending halt before waiting for session storage',
    () async {
      await runtime.start();
      runtime.power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await pumpEventQueue();
      expect(runtime.power.state.phase, PowerPhase.goodbye);
      final (loading, read) = await holdSessionRead();
      final closing = runtime.close();
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      final haltsWhileDraining = halts;
      finishRead(read);
      await loading;
      await closing;
      expect(haltsWhileDraining, 0);
      expect(halts, 0);
    },
  );
  test(
    'session replacement blocks master encoder edits until applied',
    () async {
      await runtime.start();
      runtime.control.encoderTurned(0);
      final (loading, read) = await holdSessionRead();
      final gain = engine.lastMasterGain!;
      runtime.control.encoderTurned(-16);
      await pumpEventQueue();
      final gainWhileLoading = engine.lastMasterGain;
      finishRead(read);
      await loading;
      expect(gainWhileLoading, gain);
      runtime.control.encoderTurned(-16);
      await pumpEventQueue();
      expect(engine.lastMasterGain, lessThan(gain));
    },
  );

  Future<void> prepareTrackFx() async {
    await runtime.start();
    expect(
      repository.setTrackEffects(
        channel: 0,
        effects: [
          BuiltInEffect(
            type: TrackEffectType.drive,
            slotId: 'drive',
            params: const [.2, .4, .5],
          ),
        ],
      ),
      EngineResult.ok,
    );
    expect(await repository.settleFxRecipes(), EngineResult.ok);
    await pumpEventQueue();
  }

  for (final stopEngine in [false, true]) {
    test('close saves a debounced FX drag after receipt settlement '
        '(engine stopped $stopEngine)', () async {
      await prepareTrackFx();
      engine
        ..publishFxRecipes = false
        ..commandsAreSettled = false;
      // An admitted structural edit is awaiting the audio callback. Subsequent
      // atomic knob/power edits must share its confirmation barrier.
      expect(
        repository.setTrackEffects(
          channel: 0,
          effects: repository.trackEffects(0),
        ),
        EngineResult.ok,
      );
      runtime.looper.add(
        const LooperBusEffectParamChanged(
          FxAddress(stage: FxStage.track),
          0,
          0,
          .7,
        ),
      );
      await pumpEventQueue();
      expect(engine.pendingFxRecipeRevisions, isNotEmpty);
      expect(store.fxWrites, 0);
      var closed = false;
      final closing = runtime.close().then((_) => closed = true);
      await pumpEventQueue();
      final closedBeforeReceipt = closed;
      final writesBeforeReceipt = store.fxWrites;
      if (stopEngine) {
        expect(repository.stopEngine(), EngineResult.ok);
      } else {
        engine.publishFxRecipe(owner: FxOwner.track);
      }
      await closing;
      // Also let any incorrectly detached work reveal itself before assertions.
      await pumpEventQueue();
      expect(closedBeforeReceipt, isFalse);
      expect(writesBeforeReceipt, 0);
      expect(store.fxWrites, 1);
      final saved = decodeFxChain(await settings.loadTrackFxChain(0));
      expect((saved.entries.single as BuiltInEffect).params.first, .7);
    });
  }

  test('close waits for an unawaited FX stomp and its delayed store', () async {
    await prepareTrackFx();
    store.fxWrite = Completer<void>();
    engine
      ..publishFxRecipes = false
      ..commandsAreSettled = false;
    // An admitted structural edit is awaiting the audio callback. Subsequent
    // atomic knob/power edits must share its confirmation barrier.
    expect(
      repository.setTrackEffects(
        channel: 0,
        effects: repository.trackEffects(0),
      ),
      EngineResult.ok,
    );
    runtime.control.toggleTrackChain(0);
    expect(engine.pendingFxRecipeRevisions, isNotEmpty);
    var closed = false;
    final closing = runtime.close().then((_) => closed = true);
    await pumpEventQueue();
    final closedBeforeReceipt = closed;
    final writesBeforeReceipt = store.fxWrites;
    engine.publishFxRecipe(owner: FxOwner.track);
    await store.fxWriteEntered.future;
    await pumpEventQueue();
    final closedBeforeStorage = closed;
    store.fxWrite!.complete();
    await closing;
    final writesAtClose = store.fxWrites;
    await pumpEventQueue();
    expect(closedBeforeReceipt, isFalse);
    expect(writesBeforeReceipt, 0);
    expect(closedBeforeStorage, isFalse);
    expect(writesAtClose, 1);
    expect(store.fxWrites, writesAtClose);
    final saved = decodeFxChain(await settings.loadTrackFxChain(0));
    expect(saved.chainEnabled, isFalse);
  });

  test(
    'shutdown refuses retained lane mute failure until explicit retry',
    () async {
      await runtime.start();
      store.refuseMute = true;
      runtime.looper.add(const LooperMuteToggled(0));
      await pumpEventQueue();
      expect(repository.laneMuted(0, 0), isTrue);
      expect(store.values['lane_mute.0.0'], isTrue);
      await expectLater(
        runtime.prepareShutdown(retry: false),
        throwsStateError,
      );
      store.refuseMute = false;
      await runtime.prepareShutdown(retry: true);
      expect(await settings.loadLaneMute(0, 0), isTrue);
    },
  );

  test('FX flush failure still closes every application owner', () async {
    await prepareTrackFx();
    store.refuseFx = true;
    runtime.fxPersistence.scheduleSave(
      const FxAddress(stage: FxStage.track),
      settings,
      debounce: const Duration(minutes: 1),
    );
    final disposed = <String>{};
    runtime.tempo.stream.listen((_) {}, onDone: () => disposed.add('tempo'));
    runtime.playback.stream.listen(
      (_) {},
      onDone: () => disposed.add('playback'),
    );
    runtime.record.stream.listen((_) {}, onDone: () => disposed.add('record'));
    runtime.timing.stream.listen((_) {}, onDone: () => disposed.add('timing'));
    runtime.mix.failures.listen((_) {}, onDone: () => disposed.add('mix'));
    closeFailureExpected = true;
    await expectLater(runtime.close(), throwsStateError);
    expect(disposed, {'tempo', 'playback', 'record', 'timing', 'mix'});
    expect(runtime.power.isClosed, isTrue);
    expect(runtime.session.isClosed, isTrue);
    expect(runtime.control.isClosed, isTrue);
    expect(runtime.looper.isClosed, isTrue);
    final writesAtClose = store.fxWrites;
    await pumpEventQueue();
    expect(store.fxWrites, writesAtClose);
  });

  group('Click settings owners', () {
    Future<void> settled(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(done(), isTrue);
    }

    test('flush reports current state after a capture-locked refusal, a '
        'cancelled receipt while stopped and a superseded write', () async {
      await runtime.start();
      final click = runtime.tempo.clickVolumeOwner;
      final mode = runtime.tempo.clickModeOwner;
      final idle = engine.nextSnapshot;
      engine.nextSnapshot = idle.copyWith(
        tracks: [
          const TrackSnapshot(
            state: le.TrackState.recording,
            volume: 1,
            muted: false,
            lengthFrames: 0,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          ),
          for (var i = 1; i < 8; i++) const TrackSnapshot.empty(),
        ],
      );
      expect((await mode.set(ClickMode.rec)).status, SettingStatus.rejected);
      engine
        ..nextSnapshot = idle
        ..publishClickCommands = false
        ..commandsAreSettled = false;
      final cancelled = click.set(1.5);
      await settled(() => engine.lastClickVolume == 1.5);
      repository.stopEngine();
      expect((await cancelled).status, SettingStatus.superseded);
      engine
        ..publishClickCommands = true
        ..commandsAreSettled = true;

      final stale = await click.setController(
        .25,
        lifetime: (sessionRevision: -1, mixGeneration: -1),
      );
      expect(stale.status, SettingStatus.superseded);

      expect((await click.flush()).status, SettingStatus.applied);
      expect((await mode.flush()).status, SettingStatus.applied);
      await runtime.prepareShutdown(retry: false);
      expect(engine.stopCalls, 1);
    });

    test('an owed Click volume and an owed Mixer vector do not block '
        'power-off: storage holds both, and the halt fires', () async {
      await runtime.start();
      engine
        ..publishClickCommands = false
        ..publishMixCommands = false
        ..commandsAreSettled = false;
      expect(
        (await runtime.tempo.clickVolumeOwner.set(1.5)).status,
        SettingStatus.recoveryRequired,
      );
      expect(
        (await runtime.mix.setTrackPan(.4)).status,
        MixSettingsStatus.recoveryRequired,
      );
      expect(repository.mixRecoveryRequired, isTrue);
      expect(runtime.tempo.clickVolumeOwner.ready, isFalse);
      runtime.power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      for (var i = 0; i < 200 && halts == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(runtime.power.state.phase, PowerPhase.goodbye);
      expect(halts, 1);
      // The next start replays what storage holds.
      expect(store.values['tempo.click_volume'], 1.5);
      final device = repository.state.status.deviceName;
      expect((await settings.loadMixSettings(device)).trackPans[0], .4);
      expect(engine.stopCalls, 0);
    });

    test('a Retry that cannot land an owed setting still lets power-off go '
        'ahead', () async {
      await runtime.start();
      engine
        ..publishClickCommands = false
        ..commandsAreSettled = false;
      expect(
        (await runtime.tempo.clickVolumeOwner.set(1.5)).status,
        SettingStatus.recoveryRequired,
      );
      await runtime.prepareShutdown(retry: true);
      expect(runtime.tempo.clickVolumeOwner.ready, isFalse);
      expect(store.values['tempo.click_volume'], 1.5);
      expect(engine.stopCalls, 0);
    });

    test('a Retry that cannot land an owed vector still lets power-off go '
        'ahead', () async {
      await runtime.start();
      engine
        ..publishMixCommands = false
        ..commandsAreSettled = false;
      expect(
        (await runtime.mix.setTrackPan(.4)).status,
        MixSettingsStatus.recoveryRequired,
      );
      await runtime.prepareShutdown(retry: true);
      expect(repository.mixRecoveryRequired, isTrue);
      expect(engine.stopCalls, 0);
    });

    test('an unreadable Count-in pair keeps audio running and the registry '
        'Retry repairs it for shutdown', () async {
      store.values
        ..['tempo.count_in_bars'] = 2
        ..['looper.auto_record'] = true;
      await runtime.start();
      expect(repository.sessionTransport.deviceRunning, isTrue);
      expect(runtime.tempo.recordStartOwner.ready, isFalse);
      await expectLater(
        runtime.prepareShutdown(retry: false),
        throwsStateError,
      );
      await runtime.prepareShutdown(retry: true);
      expect(store.values['tempo.count_in_bars'], 0);
      expect(store.values['looper.auto_record'], isFalse);
      expect(runtime.tempo.recordStartOwner.ready, isTrue);
      expect(engine.stopCalls, 0);
    });

    test('unreadable Hear click keeps audio running and Retry repairs it '
        'for shutdown', () async {
      store.values['tempo.click_mode'] = 9;
      await runtime.start();
      expect(repository.sessionTransport.deviceRunning, isTrue);
      expect(engine.stopCalls, 0);
      expect(runtime.tempo.clickModeOwner.ready, isFalse);
      await expectLater(
        runtime.prepareShutdown(retry: false),
        throwsStateError,
      );
      await runtime.prepareShutdown(retry: true);
      expect(store.values['tempo.click_mode'], ClickMode.off.code);
      expect(runtime.tempo.clickModeOwner.value, ClickMode.off);
      expect(engine.stopCalls, 0);
    });
  });

  test('late controller startup cannot change a disposed rig', () async {
    store.values['looper.default_mode'] = 'mute';
    store.midiRead = Completer<String?>();
    final started = runtime.start();
    await store.midiReadEntered.future;
    await runtime.close();
    store.midiRead!.complete();
    await expectLater(started, completes);
  });
}

/// Answers a stubbed `open` with a bundle that needed no conversion.
Future<OpenedSession> Function(Invocation) _opened(
  FutureOr<SessionBundle> Function(Invocation) answer,
) =>
    (invocation) async => (bundle: await answer(invocation), conversion: null);

/// A backing repository that counts refreshes.
class _CountingBacking extends BackingRepository {
  new() : this._(MockAudioEngine(), MockAudioDecoder());

  new _(MockAudioEngine engine, MockAudioDecoder decoder)
    : super(
        engine: engine,
        metering: engine,
        decoder: decoder,
        store: BackingAssetStore(
          root: () async => Directory.systemTemp.path,
          decoder: decoder,
          copier: (source, relative) async => throw UnsupportedError('copy'),
          digester: (path) async => null,
          syncDirectory: (_) {},
        ),
      );

  int refreshes = 0;
  int stops = 0;

  @override
  void stop() {
    stops++;
    super.stop();
  }

  @override
  void refresh() {
    refreshes++;
    super.refresh();
  }
}
