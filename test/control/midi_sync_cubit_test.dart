import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/system.dart';
import 'package:segno/control/control.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/testing.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_audio_engine.dart';
import '../helpers/test_log.dart';

const _din = 'din:/dev/ttyAMA0';

class _Store extends FakeKeyValueStore {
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

/// The cubit over the real repositories, on a simulated engine and simulated
/// MIDI devices.
void main() {
  late _Store store;
  late SettingsRepository settings;
  late FakeAudioEngine engine;
  late StreamController<void> ticks;
  late StreamController<le.EngineSnapshot> snapshots;
  late OpenMidiCaptures captures;
  late OpenMidiOutputs openOutputs;
  late List<le.MidiInputPort> inputs;
  late FakeMidiOutputBindings outputs;
  late LooperRepository looper;
  late InstrumentRepository instruments;
  late MidiDeviceRepository devices;

  setUp(() {
    store = _Store();
    settings = SettingsRepository(store: store);
    engine = FakeAudioEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    snapshots = StreamController<le.EngineSnapshot>.broadcast(sync: true);
    captures = OpenMidiCaptures();
    openOutputs = OpenMidiOutputs();
    inputs = [
      (id: 'drums', name: 'Drum machine', isDefault: false),
      (id: _din, name: 'MIDI In', isDefault: false),
    ];
    outputs = FakeMidiOutputBindings(
      devices: const [
        (id: _din, name: 'MIDI Out'),
        (id: 'drums', name: 'Drum machine'),
      ],
    );
    looper = LooperRepository(
      engine: engine,
      ticker: ticks.stream,
      midiOutputs: openOutputs,
    );
    instruments = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: captures,
    );
    devices = MidiDeviceRepository(
      captures: nativeMidiCaptures(
        client: () => le.MidiClient(
          bindings: FakeMidiBindings(devices: inputs),
          captures: captures,
        ),
      ),
      outputs: nativeMidiOutputs(
        client: () =>
            le.MidiOutputClient(bindings: outputs, outputs: openOutputs),
      ),
      loadSavedDevice: () async => null,
      saveSavedDevice: ({required id, required name}) async {},
      pollInterval: Duration.zero,
    );
    expect(looper.startEngine(const EngineConfig()), EngineResult.ok);
    // The first epoch: the instruments attach from here.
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
    addTearDown(() async {
      await devices.dispose();
      await instruments.dispose();
      await looper.dispose();
      await snapshots.close();
      await ticks.close();
    });
  });

  Future<MidiSyncCubit> open() async {
    final cubit = MidiSyncCubit(
      settings: settings,
      looper: looper,
      devices: devices,
      instruments: instruments,
      log: silentLog,
    );
    addTearDown(cubit.close);
    await cubit.load();
    ticks.add(null);
    await looper.settleClockSettings();
    await pumpEventQueue();
    return cubit;
  }

  int? port() => engine.simulatedClock.applied.sourcePort;

  test('by default nothing is attached, opened or sent', () async {
    final cubit = await open();
    expect(cubit.state.settings, const MidiSyncSettings());
    expect(cubit.state.sources, [
      (id: 'drums', name: 'Drum machine', connected: true),
      (id: _din, name: 'MIDI In', connected: true),
    ]);
    expect(port(), isNull);
    expect(engine.simulatedAttached, isEmpty);
    expect(openOutputs.byDevice, isEmpty);
    expect(engine.simulatedOutputConfigs, isEmpty);
  });

  test('a source is attached, selected and saved; internal frees it', () async {
    final cubit = await open();
    await cubit.selectSource('drums');
    expect(cubit.state.settings.source, (id: 'drums', name: 'Drum machine'));
    expect(engine.simulatedAttached.keys, [port()]);
    expect(await settings.loadMidiSync(), cubit.state.settings);
    ticks.add(null);
    await pumpEventQueue();
    expect(cubit.state.clock.state, ClockState.waiting);

    await cubit.setFollowTransport(on: true);
    await cubit.setStopLoopsOnLoss(on: true);
    expect(
      looper.clockSettings,
      ClockSettings(
        sourcePort: port(),
        followTransport: true,
        lossPolicy: ClockLossPolicy.stopLoops,
      ),
    );

    await cubit.selectSource(null);
    expect(port(), isNull);
    expect(engine.simulatedAttached, isEmpty);
    await cubit.selectSource('no such device');
    expect(cubit.state.settings.source, isNull);
  });

  test('saved settings apply at launch, with the source away', () async {
    const saved = MidiSyncSettings(
      source: (id: 'away', name: 'Sequencer'),
      followTransport: true,
      outputs: {
        'gone': MidiSyncOutput(name: 'Synth', clock: true, offsetMs: 4),
      },
    );
    await settings.saveMidiSync(saved);
    final cubit = await open();
    expect(cubit.state.settings, saved);
    expect(port(), instruments.midiPortOf('away'));
    expect(port(), isNotNull);
    expect(engine.simulatedAttached, isEmpty);
    expect(cubit.state.sources.last, (
      id: 'away',
      name: 'Sequencer',
      connected: false,
    ));
    expect(cubit.state.outputs.last, (
      id: 'gone',
      name: 'Synth',
      connected: false,
    ));

    // The output is plugged in.
    outputs.devices = const [(id: 'gone', name: 'Synth')];
    devices.refresh();
    expect(engine.simulatedOutputs, hasLength(1));
    expect(engine.simulatedOutputConfigs.values.single.offsetMs, 4);
  });

  test(
    'a source selected before the engine starts is applied by the start',
    () async {
      looper.stopEngine();
      final cubit = await open();
      await cubit.selectSource('drums');
      expect(port(), isNull);
      expect(looper.startEngine(const EngineConfig()), EngineResult.ok);
      await looper.settleClockSettings();
      expect(port(), instruments.midiPortOf('drums'));
    },
  );

  test('a refused source keeps the settings, saved and in force', () async {
    final cubit = await open();
    await cubit.setOutputClock('drums', on: true);
    final before = cubit.state.settings;
    engine.clockSyncRefusal = le.EngineResult.syncLocked;
    await cubit.selectSource('drums');
    expect(cubit.state.settings, before);
    expect(cubit.state.saving, isFalse);
    expect(cubit.state.notice?.kind, MidiSyncNoticeKind.sourceLocked);
    expect(await settings.loadMidiSync(), before);
    expect(engine.simulatedAttached, isEmpty);
    // An output is not held up by it.
    await cubit.setOutputPlayStop('drums', on: true);
    expect(cubit.state.outputOf('drums')!.playStop, isTrue);
  });

  test('a source the looper has not taken yet does not hold up an output, and '
      'is taken once it can be', () async {
    await settings.saveMidiSync(
      const MidiSyncSettings(source: (id: 'drums', name: 'Drum machine')),
    );
    engine.clockSyncRefusal = le.EngineResult.syncLocked;
    final cubit = await open();
    await cubit.setOutputClock('drums', on: true);
    expect(cubit.state.notice, isNull);
    expect(cubit.state.outputOf('drums')!.clock, isTrue);
    expect(engine.simulatedOutputs, hasLength(1));

    engine.clockSyncRefusal = null;
    await looper.applySession(const SessionRig());
    await pumpEventQueue();
    await looper.settleClockSettings();
    expect(port(), instruments.midiPortOf('drums'));
  });

  test(
    'a source selected while the audio device is away stays selected',
    () async {
      final cubit = await open();
      engine.clockSyncAnswers = false;
      await cubit.selectSource('drums');
      expect(cubit.state.settings.source?.id, 'drums');
      expect(cubit.state.notice, isNull);
      engine.clockSyncAnswers = true;
      ticks.add(null);
      await looper.settleClockSettings();
      expect(port(), instruments.midiPortOf('drums'));
    },
  );

  test('a write that fails changes nothing', () async {
    final cubit = await open();
    store.failNextWrite = true;
    await cubit.selectSource('drums');
    expect(cubit.state.settings, const MidiSyncSettings());
    expect(cubit.state.notice?.kind, MidiSyncNoticeKind.saveFailed);
    expect(port(), isNull);
    store.failNextWrite = true;
    await cubit.setThru(on: true);
    expect(cubit.state.notice?.number, 2);
  });

  test('unreadable settings give the defaults and say so', () async {
    store.values['midi.sync'] = 'x';
    final cubit = await open();
    expect(cubit.state.loaded, isTrue);
    expect(cubit.state.settings, const MidiSyncSettings());
    expect(cubit.state.notice?.kind, MidiSyncNoticeKind.settingsUnreadable);
    expect(store.values['midi.sync'], 'x');
  });

  test('an output is opened and attached with its clock; Play/Stop needs '
      'the clock', () async {
    final cubit = await open();
    await cubit.setOutputPlayStop('drums', on: true);
    expect(cubit.state.settings.outputs, isEmpty);
    await cubit.setOutputClock('drums', on: true);
    await cubit.setOutputPlayStop('drums', on: true);
    expect(openOutputs.byDevice.keys, ['drums']);
    expect(engine.simulatedOutputs, hasLength(1));
    expect(
      engine.simulatedOutputConfigs.values.single,
      const le.ClockOutputConfig(clock: true, playStop: true),
    );
    await cubit.setOutputClock('drums', on: false);
    expect(openOutputs.byDevice, isEmpty);
    expect(engine.simulatedOutputs, isEmpty);
    // Off keeps the rest, for when it is on again.
    expect(cubit.state.outputOf('drums')!.playStop, isTrue);
  });

  test('Thru attaches the DIN input and opens the DIN output', () async {
    final cubit = await open();
    await cubit.setThru(on: true);
    expect(engine.simulatedAttached, hasLength(1));
    expect(instruments.midiPortOf(_din), isNotNull);
    expect(openOutputs.byDevice.keys, [_din]);
    expect(engine.simulatedOutputConfigs.values.single.thru, isTrue);
    await cubit.setThru(on: false);
    expect(engine.simulatedAttached, isEmpty);
    expect(openOutputs.byDevice, isEmpty);
  });

  test('an offset is a draft until it is committed, within 10 ms', () async {
    final cubit = await open();
    await cubit.setOutputClock('drums', on: true);
    int sent() => engine.simulatedOutputConfigs.values.single.offsetMs;

    cubit
      ..turnOffset('drums', -4)
      ..turnOffset('drums', -3);
    expect(cubit.state.offsetDraft, (id: 'drums', offsetMs: -7));
    expect(sent(), 0);
    await cubit.commitOffset();
    expect(cubit.state.offsetDraft, isNull);
    expect(sent(), -7);

    cubit.turnOffset('drums', 40);
    expect(cubit.state.offsetDraft?.offsetMs, 10);
    cubit.cancelOffset();
    expect(cubit.state.offsetDraft, isNull);
    expect(sent(), -7);

    cubit.turnOffset('drums', -40);
    expect(cubit.state.offsetDraft?.offsetMs, -10);
    await cubit.resetOffset('drums');
    expect(cubit.state.offsetDraft, isNull);
    expect(sent(), 0);

    cubit.turnOffset('no such output', 1);
    expect(cubit.state.offsetDraft, isNull);
  });

  test('a change made while another is being saved is made after it', () async {
    final cubit = await open();
    await cubit.setOutputClock('drums', on: true);
    final playStop = cubit.setOutputPlayStop('drums', on: true);
    cubit.turnOffset('drums', -4);
    final offset = cubit.commitOffset();
    // Shown until it is saved; an edit after it does not change it.
    expect(cubit.state.offsetDraft, (id: 'drums', offsetMs: -4));
    cubit.turnOffset('drums', -1);
    final thru = cubit.setThru(on: true);
    await Future.wait([playStop, offset, thru]);
    expect(cubit.state.offsetDraft, (id: 'drums', offsetMs: -5));
    expect(cubit.state.outputOf('drums')!.playStop, isTrue);
    expect(cubit.state.outputOf('drums')!.offsetMs, -4);
    expect(cubit.state.settings.thru, isTrue);
    expect(cubit.state.saving, isFalse);
  });

  /// Publishes what the clock did, with [tracks] as they are.
  Future<void> publish({
    int losses = 0,
    int cut = 0,
    int detaches = 0,
    int songPositions = 0,
    List<le.TrackSnapshot>? tracks,
    bool countingIn = false,
  }) async {
    engine
      ..nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: tracks,
        countingIn: countingIn,
      )
      ..simulatedClock = le.ClockSyncSnapshot(
        state: losses == 0 ? le.ClockState.synced : le.ClockState.lost,
        applied: engine.simulatedClock.applied,
        receipt: engine.simulatedClock.receipt,
        losses: losses,
        cutFrames: cut,
        detaches: detaches,
        songPositionsRefused: songPositions,
      );
    ticks.add(null);
    await pumpEventQueue();
  }

  le.TrackSnapshot track({
    le.TrackState state = le.TrackState.stopped,
    bool pending = false,
    le.PendingLaunchAction? launch,
  }) => le.TrackSnapshot(
    state: state,
    volume: 1,
    muted: false,
    lengthFrames: 0,
    undoDepth: 0,
    rms: 0,
    peak: 0,
    pending: pending,
    pendingLaunch: launch,
  );
  final stopped = track();
  for (final (name, before, countingIn, cut, stop, effect) in [
    (
      'a take it cut short',
      track(state: le.TrackState.recording),
      false,
      480,
      false,
      ClockLossEffect.takeCut,
    ),
    (
      'a take it ended',
      track(state: le.TrackState.recording),
      false,
      0,
      true,
      ClockLossEffect.takeEnded,
    ),
    (
      'an overdub it ended',
      track(state: le.TrackState.overdubbing),
      false,
      0,
      false,
      ClockLossEffect.takeEnded,
    ),
    (
      'an armed track',
      track(pending: true),
      false,
      0,
      false,
      ClockLossEffect.startCancelled,
    ),
    (
      'a count-in to Record',
      track(launch: le.PendingLaunchAction.record),
      true,
      0,
      false,
      ClockLossEffect.startCancelled,
    ),
    (
      'a count-in to Play',
      track(launch: le.PendingLaunchAction.play),
      true,
      0,
      false,
      ClockLossEffect.playCancelled,
    ),
    ('loops that play on', stopped, false, 0, false, ClockLossEffect.loopsPlay),
    ('loops that stop', stopped, false, 0, true, ClockLossEffect.loopsStopped),
  ]) {
    test('a lost clock tells of $name', () async {
      final cubit = await open();
      await cubit.selectSource('drums');
      await cubit.setStopLoopsOnLoss(on: stop);
      await publish(tracks: [before], countingIn: countingIn);
      expect(cubit.state.notice, isNull);
      await publish(losses: 1, cut: cut, tracks: [stopped]);
      expect(cubit.state.notice?.kind, MidiSyncNoticeKind.clockLost);
      expect(cubit.state.notice?.loss, effect);
      // Told once for each loss.
      await publish(losses: 1, cut: cut, tracks: [before]);
      expect(cubit.state.notice?.number, 1);
    });
  }

  test('a track off the tempo is told once for each source, a skipped Session '
      'tempo each time, an ignored Song Position never', () async {
    final cubit = await open();
    await cubit.selectSource('drums');
    await publish(songPositions: 1);
    expect(cubit.state.notice, isNull);
    await publish(detaches: 1);
    await publish(detaches: 2);
    expect(cubit.state.notice?.number, 1);
    expect(cubit.state.notice?.kind, MidiSyncNoticeKind.trackDetached);

    await looper.applySession(
      const SessionRig(tempoBpm: 96, tempoSource: TempoSource.manual),
    );
    await pumpEventQueue();
    expect(
      cubit.state.notice,
      const MidiSyncNotice(
        MidiSyncNoticeKind.sessionTempoSkipped,
        number: 2,
        bpm: 96,
      ),
    );
  });
}
