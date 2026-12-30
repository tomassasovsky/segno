import 'dart:async';
import 'dart:convert';

import 'package:controller_repository/controller_repository.dart'
    show RawControllerInput;
import 'package:instrument_repository/instrument_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/testing.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    hide
        BuiltInEffect,
        EngineConfig,
        EngineResult,
        TrackEffectType,
        TrackState,
        kInstrumentSourceBase,
        kMaxSources;
import 'package:segno_engine/testing.dart' show FakeMidiBindings;
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/fake_audio_engine.dart';
import '../../helpers/test_log.dart';

/// A mock instruments engine whose note starts can be refused.
class RefusingInstrumentsEngine extends MockAudioEngine {
  /// What every note start answers, when set.
  le.EngineResult? noteResult;

  /// Whether the engine reports no sounds at all.
  bool noSounds = false;

  @override
  SynthCatalogue synthCatalogue() =>
      noSounds ? SynthCatalogue.empty : super.synthCatalogue();

  @override
  le.EngineResult instrumentNoteOn({
    required int slot,
    required int origin,
    required int note,
    required int velocity,
  }) =>
      noteResult ??
      super.instrumentNoteOn(
        slot: slot,
        origin: origin,
        note: note,
        velocity: velocity,
      );
}

/// A store whose writes of the [failing] keys are refused.
class FailingStore extends FakeKeyValueStore {
  /// The keys whose writes throw.
  final Set<String> failing = {};

  /// While set, string writes wait for it.
  Completer<void>? gate;

  void _pass(String key) {
    if (failing.contains(key)) throw StateError('storage refused $key');
  }

  @override
  Future<void> setString(String key, String value) async {
    await gate?.future;
    _pass(key);
    await super.setString(key, value);
  }

  @override
  Future<void> setDouble(String key, double value) async {
    _pass(key);
    await super.setDouble(key, value);
  }
}

/// The real instruments repository, but [listen] refuses while
/// [refuseListen] is set.
class ListenRefusingRepository extends InstrumentRepository {
  new({
    required super.engine,
    required super.snapshots,
    required super.midiCaptures,
  });

  /// Whether [listen] refuses every sound.
  bool refuseListen = false;

  @override
  EngineResult listen(String id, Sound sound) =>
      refuseListen ? EngineResult.invalid : super.listen(id, sound);
}

/// The instruments' real application stack on fakes: a looper over a fake
/// engine, an instruments repository over a mock one, the mix, the store,
/// and a MIDI repository over the fake host inputs [hostDevices].
class InstrumentsRig {
  /// Builds the rig; [start] loads it.
  new() {
    looperEngine = FakeAudioEngine();
    looper = LooperRepository(engine: looperEngine, ticker: looperTicks.stream)
      ..startEngine(const EngineConfig());
    mix = MixSettingsCoordinator(
      log: silentLog,
      repository: looper,
      persistence: SettingsMixPersistence(SettingsRepository(store: store)),
      device: () => 'rig',
    );
    fx = FxChainPersistence(looper: looper);
    engine = RefusingInstrumentsEngine()
      ..start(MockAudioEngine().defaultConfig);
    instruments = ListenRefusingRepository(
      engine: engine,
      snapshots: _snapshots.stream,
      midiCaptures: captures,
    );
    settings = InstrumentSettings(
      log: silentLog,
      looper: looper,
      instruments: instruments,
      settings: SettingsRepository(store: store),
      mix: mix,
      fxPersistence: fx,
      mintId: () => 'id${_minted++}',
    );
    midi = MidiDeviceRepository(
      captures: () {
        final capture = FakeMidiCapture(devices: () => hostDevices);
        midiCaptures.add(capture);
        return capture;
      },
      loadSavedDevice: () async => null,
      saveSavedDevice: ({required id, required name}) async {},
      pollInterval: Duration.zero,
    );
  }

  /// The MIDI inputs the host lists.
  final hostDevices = <MidiDevice>[];

  /// Every capture the MIDI repository built, its scanner first.
  final midiCaptures = <FakeMidiCapture>[];

  /// Lists MIDI device [id] on the host, so the MIDI repository captures it.
  void connectDevice(String id, String name) {
    hostDevices.add(MidiDevice(id: id, name: name));
    midi.refresh();
  }

  /// Takes MIDI device [id] off the host.
  void disconnectDevice(String id) {
    hostDevices.removeWhere((d) => d.id == id);
    midi.refresh();
  }

  /// Plays [input] from MIDI device [id], as its capture delivers it.
  Future<void> sendMidi(String id, RawControllerInput input) async {
    midiCaptures.firstWhere((c) => c.session?.device == id).send(input);
    await Future<void>.delayed(Duration.zero);
  }

  /// Each event polls the looper.
  final looperTicks = StreamController<void>.broadcast();

  /// The store the settings write.
  final store = FailingStore();

  /// The MIDI captures open now.
  final captures = OpenMidiCaptures();
  final _clients = <MidiClient>[];

  /// Closes every capture, as unplugging the devices does.
  void unplugAll() {
    for (final client in _clients) {
      client.close();
    }
  }

  /// Opens a capture of MIDI device [id], as plugging it in does.
  void plug(String id) => _clients.add(
    MidiClient(bindings: FakeMidiBindings(), captures: captures)
      ..open(id, (_, _, _, _) {}),
  );

  late final FakeAudioEngine looperEngine;
  late final LooperRepository looper;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence fx;
  late final RefusingInstrumentsEngine engine;
  late final ListenRefusingRepository instruments;
  late final InstrumentSettings settings;
  late final MidiDeviceRepository midi;
  final _snapshots = StreamController<EngineSnapshot>();
  int _minted = 0;

  /// The instruments the store holds.
  InstrumentsWorkingCopy get stored {
    final raw = store.values['instruments.working_copy'];
    if (raw == null) return const InstrumentsWorkingCopy();
    return InstrumentsWorkingCopy.fromJson(
      jsonDecode(raw as String) as Map<String, dynamic>,
    );
  }

  /// Loads the settings and delivers the first snapshot.
  Future<void> start() async {
    await settings.load();
    await tick();
  }

  /// Delivers an instruments snapshot.
  Future<void> tick() async {
    _snapshots.add(engine.snapshot());
    await Future<void>.delayed(Duration.zero);
  }

  /// Routes track [channel]'s first lane to [input].
  Future<void> routeFirstLane(int channel, int input) async {
    final current = looper.mixSettingsSnapshot.laneInputs[(channel, 0)] ?? 0;
    if (current >= 0) {
      await mix.setRecordingInput(
        channel: channel,
        input: current,
        selected: false,
      );
    }
    await mix.setRecordingInput(channel: channel, input: input, selected: true);
  }

  /// The looper snapshot with track 1's one lane fed by [input] in [state].
  EngineSnapshot routed({
    required int input,
    le.TrackState state = le.TrackState.playing,
  }) => looperEngine.nextSnapshot.copyWith(
    tracks: [
      TrackSnapshot(
        state: state,
        volume: 1,
        muted: false,
        lengthFrames: 4,
        undoDepth: 0,
        rms: 0,
        peak: 0,
        lanes: [
          LaneSnapshot(
            inputChannel: input,
            outputMask: 3,
            volume: 1,
            muted: false,
            lengthFrames: 4,
            rms: 0,
            peak: 0,
          ),
        ],
      ),
      for (var t = 1; t < 8; t++) const TrackSnapshot.empty(),
    ],
  );

  /// Closes everything.
  Future<void> dispose() async {
    for (final client in _clients) {
      client.dispose();
    }
    await settings.close();
    await fx.close();
    await mix.close();
    await instruments.dispose();
    await _snapshots.close();
    await looper.dispose();
    await midi.dispose();
  }
}
