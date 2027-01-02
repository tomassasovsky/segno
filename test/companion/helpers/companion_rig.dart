import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/app_runtime.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/setlists_sessions.dart';
import 'package:segno/companion/application/companion_bridge.dart';
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, NativeStorageIo, OpenMidiCaptures, PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import '../../helpers/test_backing.dart';
import '../../helpers/test_fx_catalogue.dart';
import '../../helpers/test_log.dart';
import '../../helpers/test_mix_settings.dart';

const _sampleRate = 48000;

/// The native engine with an interface that has a name while it is open, as
/// every real one does: the console keeps input settings under it.
class CompanionRigEngine extends PumpedNativeEngine {
  @override
  String get deviceName => _open ? name : '';

  /// What the interface is called.
  String name = 'Test interface';

  bool _open = false;

  @override
  le.EngineResult start(le.EngineConfig config) {
    final started = super.start(config);
    _open = started.isOk;
    return started;
  }

  @override
  le.EngineResult stop() {
    _open = false;
    return super.stop();
  }

  @override
  List<le.AudioDevice> enumerateDevices() => const [];

  /// The input whose mute the engine refuses, or null for none.
  int? refusedMute;

  @override
  le.EngineResult setMonitorInputMute({
    required int input,
    required bool muted,
  }) => input == refusedMute
      ? le.EngineResult.notReady
      : super.setMonitorInputMute(input: input, muted: muted);

  /// Whether the engine takes no chain of a track itself.
  bool refusesTrackChains = false;

  @override
  le.EngineResult setFxRecipe({
    required le.FxOwner owner,
    required le.FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) => refusesTrackChains && owner == le.FxOwner.track
      ? le.EngineResult.notReady
      : super.setFxRecipe(
          owner: owner,
          recipe: recipe,
          revision: revision,
          channel: channel,
          lane: lane,
        );

  /// The notes that were started and let go on instruments, in order.
  final notes = <String>[];

  @override
  le.EngineResult instrumentNoteOn({
    required int slot,
    required int origin,
    required int note,
    required int velocity,
  }) {
    notes.add('on $note at $velocity');
    return super.instrumentNoteOn(
      slot: slot,
      origin: origin,
      note: note,
      velocity: velocity,
    );
  }

  @override
  le.EngineResult instrumentRelease(int origin) {
    notes.add('off');
    return super.instrumentRelease(origin);
  }

  /// Whether the stems of a take wait for [makeStems].
  bool holdStems = false;
  String? _heldTake;

  @override
  le.EngineResult renderBegin(String captureDir) {
    if (!holdStems) return super.renderBegin(captureDir);
    _heldTake = captureDir;
    return le.EngineResult.ok;
  }

  @override
  le.PerformanceRenderProgress renderPoll() => _heldTake == null
      ? super.renderPoll()
      : const le.PerformanceRenderProgress(done: false, progressPercent: 0);

  /// Makes the stems that waited.
  void makeStems() {
    holdStems = false;
    final take = _heldTake!;
    _heldTake = null;
    expect(renderBegin(take), le.EngineResult.ok);
  }

  /// Whether the engine breaks when it is asked how things are.
  bool broken = false;

  @override
  EngineSnapshot snapshot() => broken
      ? throw StateError('no engine')
      // The pumped one says that it always runs.
      : super.snapshot().copyWith(isRunning: _open);
}

/// A console with its real owners over the native engine, and the bridge on
/// it. Its audio runs in real time, so a loop takes as long as it does on
/// stage and `await` lets it play.
class CompanionRig {
  new _(this.store, this.folder);

  /// Boots a console. Give the [store] and [folder] of an earlier one to boot
  /// it again. It ends with the test.
  static Future<CompanionRig> boot({
    FakeKeyValueStore? store,
    Directory? folder,
    int inputs = 4,
    int outputs = 2,
    FxCatalogueRepository? catalogue,
  }) async {
    final rig = CompanionRig._(
      store ?? FakeKeyValueStore(),
      folder ?? Directory.systemTemp.createTempSync('segno-companion-'),
    );
    addTearDown(() async {
      await rig.close();
      if (rig.folder.existsSync()) rig.folder.deleteSync(recursive: true);
    });
    await rig._boot(
      inputs: inputs,
      outputs: outputs,
      catalogue: catalogue ?? TestFxCatalogue(),
    );
    return rig;
  }

  /// What the console has saved.
  final FakeKeyValueStore store;

  /// Where its sessions and takes are.
  final Directory folder;

  /// The audio engine.
  final engine = CompanionRigEngine();

  /// The board with the footswitches, and what is plugged into it.
  final link = FakePedalLink();

  /// What the console and the bridge logged as broken.
  final log = RecordingLog();

  /// Each mix edit the console tells its player about.
  final notices = <MixSettingsOutcome>[];

  /// What every input hears.
  double sound = 0;

  /// Turns the app's own lock on.
  bool locked = false;

  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final InstrumentRepository instruments;
  late final PerformanceRepository performance;
  late final SessionRepository sessions;
  late final AppRuntime runtime;
  late final CompanionBridge bridge;

  late final Timer _audio;
  final _played = Stopwatch();
  int _frames = 0;
  final _ends = <Future<void> Function()>[];

  Future<void> _boot({
    required int inputs,
    required int outputs,
    required FxCatalogueRepository catalogue,
  }) async {
    // As the audio callback would: as many frames as time has passed.
    _played.start();
    _audio = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final due = _played.elapsedMicroseconds * _sampleRate ~/ 1000000;
      while (_frames < due) {
        final block = due - _frames < 512 ? due - _frames : 512;
        engine.pump(frames: block, input: sound);
        _frames += block;
      }
    });
    final snapshots = StreamController<EngineSnapshot>.broadcast(sync: true);
    looper = LooperRepository(engine: engine, engineSnapshots: snapshots);
    settings = SettingsRepository(store: store);
    if (await settings.loadAudioConfig() == null) {
      await settings.saveAudioConfig(
        StoredAudioConfig(
          sampleRate: _sampleRate,
          bufferFrames: 1024,
          inputChannels: inputs,
          outputChannels: outputs,
          maxLoopMinutes: 1,
        ),
      );
    }
    final guards = GuardRegistry();
    final mix = testMixSettings(looper, settings: settings);
    final booted = await tryAutoStartEngine(
      repository: looper,
      settings: settings,
      mixSettings: mix,
    );
    expect(booted.started, isTrue, reason: 'the audio starts');
    // The audio setup says how late the interface is, which ends the start.
    looper.setRecordOffset(0);
    instruments = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: OpenMidiCaptures(),
    );
    final pedal = PedalRepository(link);
    final controllers = ControllerRepository(sources: const []);
    final midi = MidiDeviceRepository(
      captures: null,
      loadSavedDevice: settings.loadMidiDevice,
      saveSavedDevice: settings.saveMidiDevice,
    );
    sessions = SessionRepository(
      guards: guards,
      engine: engine,
      sessionsRoot: () async => '${folder.path}/sessions',
      syncDirectory: (_) {},
    );
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: guards,
      engine: engine,
      exportsRoot: () async => '${folder.path}/exports',
      cacheRoot: () async => '${folder.path}/cache',
    );
    runtime = AppRuntime(
      guards: guards,
      repository: looper,
      settings: settings,
      mix: mix,
      controllers: controllers,
      midiDevices: midi,
      pedal: pedal,
      performance: performance,
      sessions: sessions,
      storage: StorageRepository(
        guards: guards,
        client: const UnsupportedUsbStorageClient(),
        exportsRoot: () async => '${folder.path}/exports',
        volumeSpace: performance.volumeSpace,
        storageIo: const NativeStorageIo(),
      ),
      backing: testBackingRepository(),
      updates: UpdateRepository(
        backend: UnsupportedPlatformBackend(
          powerOff: () async {},
          reboot: () async {},
        ),
      ),
      instruments: instruments,
    );
    mix.failures.listen(notices.add);
    bridge = CompanionBridge(
      looper: looper,
      mix: mix,
      settings: settings,
      fxPersistence: runtime.fxPersistence,
      fxEdits: runtime.fxEdits,
      fxPresets: runtime.fxPresets,
      fxCatalogue: catalogue,
      tempo: runtime.tempo,
      backing: runtime.backingSettings,
      fade: runtime.fade,
      timing: runtime.timing,
      record: runtime.record,
      playback: runtime.playback,
      transport: runtime.transport,
      control: runtime.control,
      pedal: pedal,
      tracks: runtime.tracks,
      inputs: runtime.inputs,
      outputs: runtime.outputs,
      instruments: runtime.instruments,
      session: runtime.session,
      setlists: runtime.setlists,
      sessionControls: sessions.controls,
      performance: performance,
      takeLocked: () => locked || runtime.takeLocked,
      shutsDown: () => runtime.shutsDown,
      log: log.sink,
    );
    // As the app's root does.
    final following = runtime.session.stream.listen(
      (state) => handSessionsToSetlists(runtime.setlists, state),
    );
    _ends.addAll([
      bridge.close,
      following.cancel,
      runtime.close,
      instruments.dispose,
      pedal.dispose,
      controllers.dispose,
      midi.dispose,
      () async => performance.dispose(),
      looper.dispose,
    ]);
    await runtime.start();
    bridge.start();
    await until(() => looper.lastState.tracks.isNotEmpty, what: 'the tracks');
  }

  /// Shuts the console down in the app's order. The [store] and the [folder]
  /// stay.
  Future<void> close() async {
    for (final end in [..._ends]) {
      await end();
    }
    _ends.clear();
    _audio.cancel();
  }

  /// Lets the console run until [done].
  Future<void> until(bool Function() done, {required String what}) async {
    final waited = Stopwatch()..start();
    while (!done()) {
      if (waited.elapsed > const Duration(seconds: 10)) fail('no $what');
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
  }

  /// Does what a phone asks.
  Future<CommandAnswer> run(Command command) =>
      bridge.run(command, deviceId: 'phone');

  /// What a phone that watches [boards] is shown under [key].
  T shown<T extends StateValue>(
    String key, {
    Set<String> boards = const {},
    String language = 'en',
    bool shelf = false,
  }) =>
      bridge.view(boards: boards, language: language, shelf: shelf)[key]! as T;

  /// What it is shown of track [channel].
  TrackInfo track(int channel) => shown(StateKeys.track(channel));

  /// What it is shown of input [id].
  InputInfo input(int id) => shown(StateKeys.input(id));

  /// What it is shown of the transport.
  TransportInfo get transport => shown(StateKeys.transport);

  /// Starts a take on [channel], as the foot does.
  Future<void> startTake(int channel) async {
    expect(looper.record(channel: channel), EngineResult.ok);
    await until(
      () => looper.state.tracks[channel].state == TrackState.recording,
      what: 'take on $channel',
    );
  }

  /// Records a loop of about [length] on [channel] and lets it play.
  Future<void> record(
    int channel, {
    Duration length = const Duration(milliseconds: 200),
  }) async {
    sound = .5;
    await startTake(channel);
    await Future<void>.delayed(length);
    expect(looper.record(channel: channel), EngineResult.ok);
    await until(
      () => looper.lastState.tracks[channel].state == TrackState.playing,
      what: 'loop on $channel',
    );
    sound = 0;
  }
}
