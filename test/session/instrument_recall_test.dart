import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart' show LiveSample;
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart'
    show
        EngineSnapshot,
        InstrumentDevice,
        InstrumentRoute,
        MidiClient,
        MockAudioEngine,
        NativeStorageIo,
        OpenMidiCaptures;
import 'package:segno_engine/testing.dart' show FakeMidiBindings;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/test_log.dart';

/// The test store, with writes to [failing] keys refused, after
/// [writesBeforeFailing] more writes to them succeed; the next write of a
/// [hold]-ed key waits until the test lets it go.
class _Store extends FakeKeyValueStore {
  final Set<String> failing = {};
  int writesBeforeFailing = 0;
  final Map<String, Completer<void>> _gates = {};
  final Map<String, Completer<void>> reached = {};

  /// Holds the next write of [key]; [reached] says when.
  Completer<void> hold(String key) {
    reached[key] = Completer<void>();
    return _gates[key] = Completer<void>();
  }

  @override
  Future<void> setString(String key, String value) async {
    if (failing.contains(key)) {
      if (writesBeforeFailing == 0) throw StateError('storage refused $key');
      writesBeforeFailing--;
    }
    final gate = _gates.remove(key);
    if (gate != null) {
      reached[key]!.complete();
      await gate.future;
    }
    await super.setString(key, value);
  }
}

/// The instrument repository, whose engine refuses every copy while
/// [refuse] is set.
class _InstrumentRepository extends InstrumentRepository {
  new({
    required super.engine,
    required super.snapshots,
    required super.midiCaptures,
    required super.samples,
  });

  bool refuse = false;

  @override
  EngineResult apply(InstrumentsWorkingCopy next) =>
      refuse ? EngineResult.invalid : super.apply(next);
}

/// The looper, whose session import fails while [failApply] is set.
class _Looper extends LooperRepository {
  new({required super.engine});

  bool failApply = false;

  /// Answers [loopsFit], when given.
  bool Function()? fits;

  /// The same with the memory of the sounds free.
  bool Function()? fitsFreed;

  /// Called as a session's loops go in.
  void Function()? onApply;

  @override
  bool loopsFit(SessionRig rig, {int freed = 0}) =>
      (freed > 0 ? fitsFreed : fits)?.call() ??
      super.loopsFit(rig, freed: freed);

  @override
  Future<void> applySession(
    SessionRig rig, {
    Duration clearPollInterval = const Duration(milliseconds: 8),
    int clearPollAttempts = 64,
  }) {
    onApply?.call();
    if (failApply) throw StateError('session import refused');
    return super.applySession(
      rig,
      clearPollInterval: clearPollInterval,
      clearPollAttempts: clearPollAttempts,
    );
  }
}

/// A session's instruments (#1197 D7, Part 5) saved and recalled through a
/// real [SessionCubit], the instruments' settings owner and a real
/// [LooperRepository]: slot by slot, with their live monitors and labels.
void main() {
  const key = 'instruments.working_copy';

  late _Store store;
  late SettingsRepository settings;
  late MockAudioEngine engine;
  late MockAudioEngine synth;
  late StreamController<EngineSnapshot> snapshots;
  late OpenMidiCaptures captures;
  late _Looper looper;
  late _InstrumentRepository repository;
  late InstrumentSettings instruments;
  late MixSettingsCoordinator mix;
  late FxChainPersistence fx;
  late SessionRepository sessions;
  late PerformanceRepository performance;
  late SessionCubit session;
  late Directory directory;
  final closers = <Future<void> Function()>[];
  var minted = 0;

  Future<void> tick() async {
    snapshots.add(synth.snapshot());
    await Future<void>.delayed(Duration.zero);
  }

  Future<SessionId> idOf(String name) async =>
      (await sessions.listSessions()).singleWhere((s) => s.name == name).id;

  int source(String id) => instruments.confirmed.byId(id)!.source;

  int patchOf(String soundId) => synth.synthCatalogue().byId(soundId)!.index;

  setUp(() async {
    minted = 0;
    store = _Store();
    settings = SettingsRepository(store: store);
    engine = MockAudioEngine();
    looper = _Looper(engine: engine)
      ..startEngine(const EngineConfig(sampleRate: 48000));
    synth = MockAudioEngine()..start(MockAudioEngine().defaultConfig);
    snapshots = StreamController<EngineSnapshot>();
    captures = OpenMidiCaptures();
    repository = _InstrumentRepository(
      engine: synth,
      snapshots: snapshots.stream,
      midiCaptures: captures,
      samples: (_) async =>
          LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(4)),
    );
    directory = Directory.systemTemp.createTempSync('segno-instruments-');
    final tempo = TempoSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final playback = PlaybackSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final record = RecordSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final timing = RecordTimingSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    for (final load in [
      tempo.load,
      playback.load,
      record.load,
      timing.load,
      fade.load,
    ]) {
      await load();
    }
    fx = FxChainPersistence(looper: looper);
    mix = MixSettingsCoordinator(
      log: silentLog,
      repository: looper,
      persistence: SettingsMixPersistence(settings),
      device: () => looper.state.status.deviceName,
    );
    instruments = InstrumentSettings(
      log: silentLog,
      looper: looper,
      instruments: repository,
      settings: settings,
      mix: mix,
      fxPersistence: fx,
      mintId: () => 'id${minted++}',
    );
    await instruments.load();
    await tick();
    final guards = GuardRegistry();
    sessions = SessionRepository(
      guards: guards,
      engine: engine,
      sessionsRoot: () async => directory.path,
      syncDirectory: (_) {},
    );
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: guards,
      engine: engine,
      exportsRoot: () async => directory.path,
    );
    session = SessionCubit(
      controls: SessionControls(),
      log: silentLog,
      guards: guards,
      settings: settings,
      repository: sessions,
      looper: looper,
      performance: performance,
      mixSettings: mix,
      mixPersistence: SettingsMixPersistence(settings),
      fxPersistence: fx,
      captureSettings: SessionSettingsCoordinator(
        looper: looper,
        mix: mix,
        fx: fx,
        owners: SettingsOwners([
          ...tempo.owners,
          ...playback.owners,
          ...record.owners,
          ...timing.owners,
          ...fade.owners,
          ...instruments.owners,
        ]),
        tempo: tempo,
        playback: playback,
        record: record,
        timing: timing,
        fade: fade,
        instruments: instruments,
      ),
    );
    closers
      ..clear()
      ..addAll([
        session.close,
        instruments.close,
        fade.close,
        timing.close,
        record.close,
        playback.close,
        tempo.close,
        mix.close,
        fx.close,
        repository.dispose,
        snapshots.close,
        looper.dispose,
      ]);
  });

  tearDown(() async {
    for (final close in closers) {
      await close();
    }
    performance.dispose();
    directory.deleteSync(recursive: true);
  });

  Future<void> add(String soundId, String name) async {
    final added = await instruments.add(soundId: soundId, name: name);
    expect(added.outcome!.isOk, isTrue);
    expect(added.hearLive!.isOk, isTrue);
  }

  /// Rewrites saved session [name]'s manifest with [edit].
  Future<void> rewrite(
    String name,
    void Function(Map<String, dynamic> manifest) edit,
  ) async {
    final file = File(
      '${await sessions.bundlePathOf(await idOf(name))}/'
      '${Session.manifestName}',
    );
    final manifest =
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    edit(manifest);
    file.writeAsStringSync(jsonEncode(manifest));
  }

  test('recalling a session with two instruments into a rig with three '
      'leaves two, with their Hear live, and no note sounds', () async {
    await add('pad', 'Pad');
    await add('synth-bass', 'Bass');
    await session.saveAs('Two');
    await add('lead', 'Lead');
    expect(looper.isSource(source('id2')), isTrue);
    await session.saveAs('Three');
    synth.instrumentCalls.clear();

    await session.open(await idOf('Two'));
    await tick();

    expect(session.state.status, SessionStatus.success);
    expect(session.state.unavailableInstruments, isEmpty);
    expect(instruments.confirmed.instruments.map((i) => i.name), [
      'Pad',
      'Bass',
    ]);
    final stored = InstrumentsWorkingCopy.fromJson(
      jsonDecode(store.values[key]! as String) as Map<String, dynamic>,
    );
    expect(stored, instruments.confirmed);
    // The third slot is no source, and its saved Hear live is gone.
    expect(looper.isSource(kInstrumentSourceBase + 2), isFalse);
    expect(
      await settings.loadMonitorInputMode(kInstrumentSourceBase + 2),
      isNull,
    );
    // The two that stay are heard live as they were saved.
    for (final id in ['id0', 'id1']) {
      expect(looper.isSource(source(id)), isTrue);
      expect(looper.monitorMode(source(id)), MonitorMode.on);
      expect(await settings.loadMonitorInputMode(source(id)), 'on');
    }
    final patches = synth.snapshot().instruments.patches;
    expect(patches.take(3), [patchOf('pad'), patchOf('synth-bass'), -1]);
    // The recall plays nothing.
    expect(
      synth.instrumentCalls.where(
        (c) => c.contains('Note') || c.contains('Chord'),
      ),
      isEmpty,
    );
    expect(synth.simulatedVoices, isEmpty);
  });

  test(
    'a session naming a sound this build lacks completes, keeps that '
    'slot silent with its definition and Hear live, and reports it',
    () async {
      await add('pad', 'Pad');
      await add('synth-bass', 'Bass');
      await session.saveAs('Odd');
      await rewrite('Odd', (m) {
        final definitions =
            (m['instruments'] as Map<String, dynamic>)['definitions'] as List;
        (definitions.first as Map<String, dynamic>)['soundId'] = 'theremin';
      });
      await session.saveAs('Other');
      await instruments.remove('id1');

      await session.open(await idOf('Odd'));
      await tick();

      expect(session.state.status, SessionStatus.success);
      expect(session.state.unavailableInstruments, ['Pad']);
      expect(repository.state.unavailable, {'id0'});
      expect(instruments.confirmed.byId('id0')!.soundId, 'theremin');
      expect(instruments.confirmed.byId('id1')!.soundId, 'synth-bass');
      final patches = synth.snapshot().instruments.patches;
      expect(patches[0], -1);
      expect(patches[1], patchOf('synth-bass'));
      // The silent slot keeps its source and its Hear live.
      expect(looper.isSource(source('id0')), isTrue);
      expect(looper.monitorMode(source('id0')), MonitorMode.on);
    },
  );

  test('a session keeps a Live device sound as its values: it plays again '
      'with no preset file anywhere, and a device this build lacks is '
      'reported like an unknown sound (SEG-109)', () async {
    final drift = AbletonSound(
      device: 'Drift',
      presetName: 'Bass One',
      values: {
        for (final p in repository.parametersOfDevice('Drift')) p.name: p.min,
        // Kept as the preset stores it, never edited.
        'Global_SerialNumber': 0,
      },
    );
    for (final name in ['Drift', 'Glass']) {
      final added = await instruments.addAbletonPreset(
        sound: drift,
        name: name,
      );
      expect(added.outcome!.isOk, isTrue);
    }
    await session.saveAs('Devices');
    await rewrite('Devices', (m) {
      final definitions =
          (m['instruments'] as Map<String, dynamic>)['definitions'] as List;
      ((definitions.last as Map<String, dynamic>)['ableton']
              as Map<String, dynamic>)['device'] =
          'A device this build lacks';
    });
    await instruments.chooseSound('id0', 'pad');
    await instruments.remove('id1');
    await session.saveAs('Other');
    expect(synth.simulatedDevice(0), isNull);

    await session.open(await idOf('Devices'));
    await tick();

    expect(session.state.status, SessionStatus.success);
    expect(session.state.unavailableInstruments, ['Glass']);
    expect(repository.state.unavailable, {'id1'});
    expect(instruments.confirmed.byId('id0')!.sound, drift);
    expect(
      (instruments.confirmed.byId('id1')!.sound as AbletonSound).device,
      'A device this build lacks',
    );
    expect(synth.simulatedDevice(0), InstrumentDevice.drift);
    expect(synth.simulatedDevice(1), isNull);
    expect(synth.snapshot().instruments.patches[0], -1);
    expect(looper.isSource(source('id1')), isTrue);
  });

  test('a recalled MIDI device that is not plugged in leaves the instrument '
      'disconnected, its device kept', () async {
    await add('pad', 'Pad');
    expect(
      (await instruments.setMidiInput(
        'id0',
        const MidiNoteInput(enabled: true, deviceId: 'usb:gone', channel: 3),
      )).isOk,
      isTrue,
    );
    await session.saveAs('Keys');
    await session.saveAs('Other');
    await instruments.remove('id0');

    await session.open(await idOf('Keys'));
    await tick();

    expect(session.state.status, SessionStatus.success);
    final midi = instruments.confirmed.byId('id0')!.midi;
    expect(midi.deviceId, 'usb:gone');
    expect(midi.enabled, isTrue);
    expect(synth.simulatedRoutes[0], InstrumentRoute.disabled);
    expect(repository.state.disconnected, {'id0'});
    // Plugged in again, it plays the instrument.
    final client = MidiClient(bindings: FakeMidiBindings(), captures: captures)
      ..open('usb:gone', (_, _, _, _) {});
    addTearDown(client.dispose);
    await tick();
    await tick();
    expect(repository.state.disconnected, isEmpty);
    expect(synth.simulatedRoutes[0].midiEnabled, isTrue);
  });

  test('a failed write of the instruments during a recall leaves the '
      'instruments, their sources and the session as they were', () async {
    await add('pad', 'Pad');
    await session.saveAs('One');
    await add('synth-bass', 'Bass');
    await add('lead', 'Lead');
    await session.saveAs('Three');
    final before = instruments.confirmed;
    final record = store.values[key];
    store.failing.add(key);

    await session.open(await idOf('One'));
    await tick();

    expect(session.state.status, SessionStatus.failure);
    expect(session.state.currentSessionName, 'Three');
    expect(instruments.confirmed, before);
    expect(repository.workingCopy, before);
    expect(store.values[key], record);
    expect(looper.isSource(kInstrumentSourceBase + 2), isTrue);
    expect(synth.snapshot().instruments.patches.take(3), [
      patchOf('pad'),
      patchOf('synth-bass'),
      patchOf('lead'),
    ]);
  });

  /// Three instruments live, with session One holding only the first.
  Future<InstrumentsWorkingCopy> threeAfterOne() async {
    await add('pad', 'Pad');
    await session.saveAs('One');
    await add('synth-bass', 'Bass');
    await add('lead', 'Lead');
    await session.saveAs('Three');
    return instruments.confirmed;
  }

  void expectThree(InstrumentsWorkingCopy before, Object? record) {
    expect(instruments.confirmed, before);
    expect(repository.workingCopy, before);
    expect(store.values[key], record);
    for (final i in before.instruments) {
      expect(looper.isSource(i.source), isTrue);
    }
    expect(synth.snapshot().instruments.patches.take(3), [
      patchOf('pad'),
      patchOf('synth-bass'),
      patchOf('lead'),
    ]);
  }

  test('instruments the engine refuses are not stored, and the recall '
      'fails with the instruments as they were', () async {
    final before = await threeAfterOne();
    final record = store.values[key];
    repository.refuse = true;

    await session.open(await idOf('One'));
    await tick();

    expect(session.state.status, SessionStatus.failure);
    expect(session.state.currentSessionName, 'Three');
    expectThree(before, record);
  });

  test(
    'a failed import puts the previous instruments back with the mix',
    () async {
      final before = await threeAfterOne();
      final record = store.values[key];
      looper.failApply = true;

      await session.open(await idOf('One'));
      await tick();

      expect(session.state.status, SessionStatus.failure);
      expect(session.state.errorMessage, contains('session import refused'));
      expectThree(before, record);
    },
  );

  test('a session opens on its first instrument, and one that fails to open '
      'leaves the keyboard on the instrument it plays', () async {
    await add('pad', 'Pad');
    await add('synth-bass', 'Bass');
    for (final id in ['id0', 'id1']) {
      await instruments.setMidiInput(id, const MidiNoteInput(enabled: true));
    }
    await session.saveAs('One');
    await session.saveAs('Two');
    repository.choose('id1');

    looper.failApply = true;
    await session.open(await idOf('One'));
    expect(session.state.status, SessionStatus.failure);
    expect(repository.state.chosen!.name, 'Bass');

    looper.failApply = false;
    await session.open(await idOf('One'));
    expect(session.state.status, SessionStatus.success);
    expect(repository.state.chosen!.name, 'Pad');
  });

  test('a failed import whose instruments cannot be put back asks for '
      'recovery', () async {
    await threeAfterOne();
    looper.failApply = true;
    // The recalled instruments are stored; putting the previous ones back
    // is refused.
    store
      ..failing.add(key)
      ..writesBeforeFailing = 1;

    await session.open(await idOf('One'));
    await tick();

    expect(session.state.status, SessionStatus.failure);
    expect(
      session.state.errorMessage,
      contains('Instruments recovery required'),
    );
  });

  test('a recall whose boot fails names the unavailable instruments when '
      'Retry completes it', () async {
    await add('pad', 'Pad');
    await session.saveAs('Odd');
    await rewrite('Odd', (m) {
      final definitions =
          (m['instruments'] as Map<String, dynamic>)['definitions'] as List;
      (definitions.single as Map<String, dynamic>)['soundId'] = 'theremin';
    });
    await session.saveAs('Other');
    store.failing.add('monitor_input_mode.$kInstrumentSourceBase');

    await session.open(await idOf('Odd'));
    await tick();
    expect(session.state.status, SessionStatus.failure);
    expect(session.state.bootRecoveryRequired, isTrue);
    expect(session.state.unavailableInstruments, isEmpty);

    store.failing.clear();
    await session.retryLoadedSession();

    expect(session.state.status, SessionStatus.success);
    expect(session.state.outcome, SessionOutcome.loaded);
    expect(session.state.currentSessionName, 'Odd');
    expect(session.state.unavailableInstruments, ['Pad']);
  });

  test('a removal whose label write waits does not retire the instrument a '
      'recall puts in its slot', () async {
    await add('pad', 'Pad');
    await session.saveAs('Pad');
    await session.saveAs('Other');
    final slot = source('id0');
    final gate = store.hold(key);
    final removing = instruments.remove('id0');
    await store.reached[key]!.future;
    final opening = session.open(await idOf('Pad'));
    await pumpEventQueue();
    gate.complete();
    await removing;
    await opening;
    await tick();
    await fx.flush();

    expect(session.state.status, SessionStatus.success);
    expect(instruments.confirmed.byId('id0')!.source, slot);
    expect(instruments.confirmed.tombstones, isEmpty);
    expect(looper.isSource(slot), isTrue);
    expect(looper.monitorMode(slot), MonitorMode.on);
    expect(looper.mixSettingsSnapshot.monitorLevels[slot], kNewInstrumentLevel);
    expect(await settings.loadMonitorInputMode(slot), 'on');
  });

  group('the memory for the loops of a session (SEG-300)', () {
    AbletonSound sampled(String name) => AbletonSound(
      device: 'InstrumentImpulse',
      presetName: name,
      values: {
        for (final p in repository.parametersOfDevice('InstrumentImpulse'))
          p.name: p.min,
      },
      zones: [
        SampleZone(
          place: 'Samples/$name.wav',
          values: const {'Slot': 0, 'Start': 0, 'End': 100},
        ),
      ],
    );

    int samples() => synth.simulatedPadSamples(0).length;

    setUp(() async {
      for (final name in ['Opened', 'Open']) {
        if (instruments.confirmed.byId('id0') != null) {
          await instruments.remove('id0');
        }
        minted = 0;
        final added = await instruments.addAbletonPreset(
          sound: sampled(name),
          name: name,
        );
        expect(added.outcome!.isOk, isTrue);
        await tick();
        await session.saveAs(name);
      }
      await pumpEventQueue();
      expect(samples(), 1);
    });

    test('is asked for once the sounds before are gone, and the sounds of '
        'the session come after its loops', () async {
      int? atApply;
      looper
        ..fits = (() => samples() == 0)
        ..onApply = () => atApply = samples();

      await session.open(await idOf('Opened'));
      await tick();
      await pumpEventQueue();

      expect(session.state.status, SessionStatus.success);
      expect(atApply, 0);
      expect(samples(), 1);
      expect(instruments.confirmed.byId('id0')!.name, 'Opened');
    });

    test('is given that of a sound that stays, when the loops need '
        'it', () async {
      await session.saveAs('Same');
      final same = await idOf('Same');
      await session.open(await idOf('Open'));
      await pumpEventQueue();
      expect(samples(), 1);
      int? atApply;
      looper
        ..fits = (() => samples() == 0)
        ..fitsFreed = (() => true)
        ..onApply = () => atApply = samples();

      await session.open(same);
      await tick();
      await pumpEventQueue();

      expect(session.state.status, SessionStatus.success);
      expect(atApply, 0);
      expect(samples(), 1);
    });

    test('is not taken from a sound that stays for loops that would not fit '
        'without it either', () async {
      await session.saveAs('Same');
      final same = await idOf('Same');
      await session.open(await idOf('Open'));
      await pumpEventQueue();
      looper
        ..fits = (() => false)
        ..fitsFreed = () => false;
      synth.instrumentCalls.clear();

      await session.open(same);
      await pumpEventQueue();

      expect(session.state.error, SessionError.notEnoughMemory);
      expect(synth.instrumentCalls, isNot(contains('setPadSamples')));
      expect(samples(), 1);
    });

    test('is not taken from a sound that goes either, for loops that would '
        'not fit without it', () async {
      looper
        ..fits = (() => false)
        ..fitsFreed = () => false;
      synth.instrumentCalls.clear();

      await session.open(await idOf('Opened'));
      await tick();
      await pumpEventQueue();

      expect(session.state.error, SessionError.notEnoughMemory);
      expect(synth.instrumentCalls, isNot(contains('setPadSamples')));
      expect(samples(), 1);
      expect(instruments.confirmed.byId('id0')!.name, 'Open');
    });

    test('is not taken from a sound that stays when it runs out only after '
        'the sounds were asked', () async {
      await session.saveAs('Same');
      final same = await idOf('Same');
      await session.open(await idOf('Open'));
      await pumpEventQueue();
      var asked = 0;
      looper
        ..fits = (() => false)
        ..fitsFreed = () => ++asked == 1;
      synth.instrumentCalls.clear();

      await session.open(same);
      await pumpEventQueue();

      expect(session.state.error, SessionError.notEnoughMemory);
      expect(asked, 2);
      expect(synth.instrumentCalls, isNot(contains('setPadSamples')));
      expect(samples(), 1);
    });

    test('goes back to a sound that went when the loops do not fit after '
        'all', () async {
      await session.saveAs('Same');
      final same = await idOf('Same');
      await session.open(await idOf('Open'));
      await pumpEventQueue();
      final asked = <int>{};
      looper
        ..fits = () {
          asked.add(samples());
          return false;
        }
        ..fitsFreed = () => true;

      await session.open(same);
      await tick();
      await pumpEventQueue();

      expect(session.state.error, SessionError.notEnoughMemory);
      expect(asked, {1, 0});
      expect(samples(), 1);
    });

    test('is asked for again while the engine lets the sounds go', () async {
      var asked = 0;
      looper.fits = () => ++asked == 4;

      await session.open(await idOf('Opened'));

      expect(session.state.status, SessionStatus.success);
      expect(asked, 4);
    });

    test('refuses a session that needs more, and the open one keeps its '
        'instruments', () async {
      var applied = false;
      looper
        ..fits = (() => false)
        ..onApply = () => applied = true;
      final opened = await idOf('Opened');

      await session.open(opened);
      await tick();
      await pumpEventQueue();

      expect(session.state.status, SessionStatus.failure);
      expect(session.state.error, SessionError.notEnoughMemory);
      expect(session.state.failedSessionId, opened);
      expect(session.state.currentSessionName, 'Open');
      expect(applied, isFalse);
      expect(samples(), 1);
      expect(instruments.confirmed.byId('id0')!.name, 'Open');
      expect(looper.state.transport.deviceRunning, isTrue);
    });
  });
}
