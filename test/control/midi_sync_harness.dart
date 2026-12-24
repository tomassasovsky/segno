import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/system.dart';
import 'package:segno/control/cubit/midi_sync_cubit.dart';
import 'package:segno/control/view/midi_sync/midi_sync_page.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/testing.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_audio_engine.dart';
import '../helpers/test_log.dart';
import '../settings/view/destination_harness.dart';

/// The console's DIN output.
const dinId = 'din:/dev/ttyAMA0';

/// The DIN output, as the console lists it.
const ({String id, String name}) dinPort = (id: dinId, name: 'MIDI Out');

/// A USB drum machine.
const ({String id, String name}) drumsPort = (
  id: 'drums',
  name: 'Drum machine',
);

/// The console's DIN input, as the console lists it.
const le.MidiInputPort dinInput = (
  id: dinId,
  name: 'MIDI In',
  isDefault: false,
);

/// The drum machine's MIDI input.
const le.MidiInputPort drumsInput = (
  id: 'drums',
  name: 'Drum machine',
  isDefault: false,
);

/// The settings that make the drum machine set the tempo.
const followsDrums = MidiSyncSettings(
  source: (id: 'drums', name: 'Drum machine'),
);

/// A store whose writes a test can refuse.
class MidiSyncStore extends FakeKeyValueStore {
  /// Whether the next write fails.
  bool failNextWrite = false;

  @override
  Future<void> setString(String key, String value) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('storage refused');
    }
    await super.setString(key, value);
  }
}

/// The Clock & sync page over the real cubit and repositories, on a simulated
/// engine and simulated MIDI outputs.
class MidiSyncHarness {
  /// The settings store.
  final MidiSyncStore store = MidiSyncStore();

  /// The settings, for what was saved.
  late final SettingsRepository settings = SettingsRepository(store: store);

  /// The providers around the page.
  final DestinationHarness destination = DestinationHarness();

  /// The page's cubit.
  late MidiSyncCubit cubit;

  /// The simulated engine, for what the clock does and what it refuses.
  final FakeAudioEngine engine = FakeAudioEngine();

  final _ticks = StreamController<void>.broadcast(sync: true);

  late FakeMidiOutputBindings _bindings;
  late MidiDeviceRepository _devices;

  /// Plugs in [outputs], and only those.
  Future<void> plug(
    WidgetTester tester,
    List<({String id, String name})> outputs,
  ) async {
    _bindings.devices = outputs;
    _devices.refresh();
    await tester.pumpAndSettle();
  }

  /// Publishes what the other device's clock does.
  Future<void> clock(
    WidgetTester tester,
    le.ClockState state, {
    double bpm = 0,
    bool outOfRange = false,
    bool tempoHeld = false,
    int losses = 0,
  }) async {
    engine.simulatedClock = le.ClockSyncSnapshot(
      state: state,
      applied: engine.simulatedClock.applied,
      receipt: engine.simulatedClock.receipt,
      bpm: bpm,
      outOfRange: outOfRange,
      tempoHeld: tempoHeld,
      losses: losses,
    );
    _ticks.add(null);
    await tester.pumpAndSettle();
  }

  /// The last notice's kind.
  MidiSyncNoticeKind? get notice => cubit.state.notice?.kind;

  /// Shows the page, or [home], with the [outputs] plugged in and [saved]
  /// settings. An output opens with [openResult].
  Future<void> pump(
    WidgetTester tester, {
    List<({String id, String name})> outputs = const [dinPort, drumsPort],
    List<le.MidiInputPort> inputs = const [drumsInput, dinInput],
    MidiSyncSettings saved = const MidiSyncSettings(),
    TransportState transport = const TransportState(
      tempoBpm: 120,
      tempoSource: TempoSource.manual,
    ),
    List<Track> tracks = const [],
    Widget home = const MidiSyncPage(),
    Locale locale = const Locale('en'),
    bool largeText = false,
    int openResult = 0,
  }) async {
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await settings.saveMidiSync(saved);
    final open = OpenMidiOutputs();
    final looper = LooperRepository(
      engine: engine,
      ticker: _ticks.stream,
      midiOutputs: open,
    );
    final captures = OpenMidiCaptures();
    final snapshots = StreamController<le.EngineSnapshot>.broadcast(sync: true);
    final instruments = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: captures,
    );
    looper.startEngine(const EngineConfig());
    // The first epoch: the MIDI inputs get their ports from here.
    snapshots.add(
      const le.EngineSnapshot.initial().copyWith(
        instruments: const le.InstrumentsSnapshot(
          patches: [-1, -1, -1, -1, -1, -1, -1, -1],
          voices: [0, 0, 0, 0, 0, 0, 0, 0],
          peaks: [0, 0, 0, 0, 0, 0, 0, 0],
          monitorPeaks: [0, 0, 0, 0, 0, 0, 0, 0],
          synthEpoch: 1,
        ),
      ),
    );
    _bindings = FakeMidiOutputBindings(devices: outputs)
      ..openResult = openResult;
    final devices = _devices = MidiDeviceRepository(
      captures: nativeMidiCaptures(
        client: () => le.MidiClient(
          bindings: FakeMidiBindings(devices: inputs),
          captures: captures,
        ),
      ),
      outputs: nativeMidiOutputs(
        client: () => le.MidiOutputClient(bindings: _bindings, outputs: open),
      ),
      loadSavedDevice: () async => null,
      saveSavedDevice: ({required id, required name}) async {},
      pollInterval: Duration.zero,
    );
    cubit = MidiSyncCubit(
      settings: settings,
      looper: looper,
      devices: devices,
      instruments: instruments,
      log: silentLog,
    );
    await cubit.load();
    _ticks.add(null);
    addTearDown(() {
      unawaited(cubit.close());
      unawaited(devices.dispose());
      unawaited(instruments.dispose());
      unawaited(looper.dispose());
      unawaited(snapshots.close());
      unawaited(_ticks.close());
    });
    await destination.pump(
      tester,
      looperState: LooperState(transport: transport, tracks: tracks),
      largeText: largeText,
      home: BlocProvider<MidiSyncCubit>.value(value: cubit, child: home),
    );
    await tester.pumpAndSettle();
  }

  /// Taps the control [key].
  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  /// The notices the page's app shows.
  NoticesCubit get notices => destination.notices;
}
