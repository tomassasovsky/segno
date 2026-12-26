import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/owned_setting.dart';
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
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/fake_audio_engine.dart';
import '../../helpers/test_log.dart';

/// The test store: writes and removals of [failing] keys (and the next one
/// of a [failOnce] key) are refused, and
/// one of a [hold]-ed key waits until the test lets it go.
class _Store extends FakeKeyValueStore {
  final Set<String> failing = {};

  /// Keys whose next write or removal alone is refused.
  final Set<String> failOnce = {};
  final Map<String, Completer<void>> _gates = {};
  final Map<String, Completer<void>> reached = {};

  /// Holds the next write or removal of [key]; [reached] says when.
  Completer<void> hold(String key) {
    reached[key] = Completer<void>();
    return _gates[key] = Completer<void>();
  }

  Future<void> _pass(String key) async {
    if (failing.contains(key) || failOnce.remove(key)) {
      throw StateError('storage refused $key');
    }
    final gate = _gates.remove(key);
    if (gate == null) return;
    reached[key]!.complete();
    await gate.future;
  }

  @override
  Future<void> setString(String key, String value) async {
    await _pass(key);
    await super.setString(key, value);
  }

  @override
  Future<void> remove(String key) async {
    await _pass(key);
    await super.remove(key);
  }
}

/// The instrument repository, whose engine refuses every copy while
/// [refuse] is set.
class _RefusingInstruments extends InstrumentRepository {
  new({
    required super.engine,
    required super.snapshots,
    required super.midiCaptures,
  });

  bool refuse = false;

  @override
  EngineResult apply(InstrumentsWorkingCopy next) =>
      refuse ? EngineResult.invalid : super.apply(next);
}

void main() {
  const key = 'instruments.working_copy';
  const pad = 6;
  const lead = 5;

  late _Store store;
  late FakeAudioEngine looperEngine;
  late LooperRepository looper;
  late MockAudioEngine engine;
  late StreamController<EngineSnapshot> snapshots;
  late InstrumentRepository instruments;
  late InstrumentSettings settings;
  late MixSettingsCoordinator mix;
  late FxChainPersistence fx;

  /// Patch [id] with its defaults, as Listen auditions it (zeros for an
  /// unknown id).
  PatchSound patch(String id) => PatchSound(
    id: id,
    params: instruments.soundDefaults(id) ?? const [0, 0, 0],
  );
  late int minted;

  InstrumentSettings build() => InstrumentSettings(
    log: silentLog,
    looper: looper,
    instruments: instruments,
    settings: SettingsRepository(store: store),
    mix: mix,
    fxPersistence: fx,
    mintId: () => 'id${minted++}',
  );

  Future<void> tick() async {
    snapshots.add(engine.snapshot());
    await Future<void>.delayed(Duration.zero);
  }

  InstrumentsWorkingCopy stored() => InstrumentsWorkingCopy.fromJson(
    jsonDecode(store.values[key]! as String) as Map<String, dynamic>,
  );

  setUp(() async {
    minted = 0;
    store = _Store();
    looperEngine = FakeAudioEngine();
    looper = LooperRepository(
      engine: looperEngine,
      ticker: const Stream.empty(),
    )..startEngine(const EngineConfig());
    mix = MixSettingsCoordinator(
      log: silentLog,
      repository: looper,
      persistence: SettingsMixPersistence(SettingsRepository(store: store)),
      device: () => 'rig',
    );
    fx = FxChainPersistence(looper: looper);
    engine = MockAudioEngine()..start(MockAudioEngine().defaultConfig);
    snapshots = StreamController<EngineSnapshot>();
    instruments = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: OpenMidiCaptures(),
    );
    settings = build();
    await settings.load();
    await tick();
  });

  tearDown(() async {
    await settings.close();
    await fx.close();
    await mix.close();
    await instruments.dispose();
    await snapshots.close();
    await looper.dispose();
  });

  test('an empty store loads no instruments and writes nothing', () {
    expect(settings.confirmed, const InstrumentsWorkingCopy());
    expect(store.values.keys.where((k) => k == key), isEmpty);
    expect(settings.owner.key, OwnedSetting.instruments);
  });

  test('add stores the instrument and plays it, controllers off', () async {
    final result = await settings.add(soundId: 'pad', name: 'Pad');
    expect(result.outcome!.isOk, isTrue);
    final added = stored().byId('id0')!;
    expect(added.slot, 0);
    expect(added.params, [42, 60, 72]);
    expect(added.midi.enabled, isFalse);
    expect(added.keys.enabled, isFalse);
    expect(engine.snapshot().instruments.patches[0], pad);
    expect(
      (await settings.add(soundId: 'theremin', name: 'X')).outcome!.status,
      SettingStatus.rejected,
    );
  });

  test('a new instrument is a source, heard live at 75 % to outputs 1-2 '
      '(#1197)', () async {
    expect(looper.isSource(kInstrumentSourceBase), isFalse);
    final added = await settings.add(soundId: 'pad', name: 'Pad');
    expect(added.hearLive!.isOk, isTrue);
    expect(looper.isSource(kInstrumentSourceBase), isTrue);
    expect(
      looper.state.liveSources.last,
      const LiveSource.instrument(slot: 0, instrument: 'id0', name: 'Pad'),
    );
    expect(looper.monitorMode(kInstrumentSourceBase), MonitorMode.on);
    expect(looper.monitorOutput(kInstrumentSourceBase), 0x3);
    expect(
      looper.mixSettingsSnapshot.monitorLevels[kInstrumentSourceBase],
      kNewInstrumentLevel,
    );
    final saved = SettingsRepository(store: store);
    expect(await saved.loadMonitorInputMode(kInstrumentSourceBase), 'on');
    expect(await saved.loadMonitorOutput(kInstrumentSourceBase), 0x3);
    expect(
      await saved.loadMonitorVolume(kInstrumentSourceBase),
      kNewInstrumentLevel,
    );
    // A restart reports the stored instruments to the looper again.
    looper.setInstrumentSources(const []);
    await settings.close();
    settings = build();
    await settings.load();
    expect(looper.isSource(kInstrumentSourceBase), isTrue);
  });

  group('a new instrument audition', () {
    const source = kInstrumentSourceBase;
    int sounding() =>
        engine.snapshot().instruments.voices.reduce((a, b) => a + b);

    test('is heard live in the engine alone and nothing saves it', () async {
      final saved = SettingsRepository(store: store);
      MonitorCubit monitors() => MonitorCubit(
        repository: looper,
        settings: saved,
        mixSettings: mix,
        fxPersistence: fx,
      );
      final cubit = monitors();
      addTearDown(cubit.close);
      await cubit.load();

      expect(
        settings.auditionNew(patch('lead'), note: 60),
        NewAudition.playing,
      );
      expect(settings.auditioningNew, isTrue);
      expect(instruments.newAuditionSlot, 0);
      expect(sounding(), 1);
      expect(looperEngine.monitorInputEnabled[source], isTrue);
      expect(looperEngine.monitorOutput[source], 0x3);
      // The looper holds no monitor for the slot, so the monitor owner has
      // nothing to show or save.
      expect(looper.hasMonitor(source), isFalse);
      await pumpEventQueue();
      await fx.flush();
      expect(cubit.state.hasInput(source), isFalse);
      expect(await saved.loadMonitorInputMode(source), isNull);

      settings.discardNewAudition(); // Cancel
      await pumpEventQueue();
      await fx.flush();
      expect(settings.auditioningNew, isFalse);
      expect(instruments.newAuditionSlot, isNull);
      expect(sounding(), 0);
      expect(looperEngine.monitorInputEnabled[source], isFalse);
      expect(await saved.loadMonitorInputMode(source), isNull);
      expect(await saved.loadMonitorOutput(source), isNull);
      expect(await saved.loadMonitorMute(source), isNull);
      expect(store.values.containsKey(key), isFalse);

      // A fresh boot restores nothing for the slot.
      final restarted = monitors();
      addTearDown(restarted.close);
      await restarted.load();
      expect(restarted.state.hasInput(source), isFalse);
      expect(looper.hasMonitor(source), isFalse);
      expect(looper.sourceNamed(source), isFalse);
      settings.discardNewAudition(); // nothing to discard
    });

    test('forgets a monitor saved for the free slot', () async {
      final saved = SettingsRepository(store: store);
      await saved.saveMonitorInputMode(source, mode: 'on');
      settings
        ..auditionNew(patch('lead'), note: 60)
        ..discardNewAudition();
      await pumpEventQueue();
      await fx.flush();
      expect(await saved.loadMonitorInputMode(source), isNull);
    });

    test('a session that takes its slot ends it first', () async {
      settings.auditionNew(patch('lead'), note: 60);
      expect(sounding(), 1);
      await settings.owner.runExclusive(
        () => settings.installSession(
          const InstrumentsWorkingCopy(
            instruments: [
              Instrument(
                id: 'recalled',
                slot: 0,
                name: 'Pad',
                sound: PatchSound(id: 'pad', params: [42, 60, 72]),
              ),
            ],
          ),
        ),
      );
      await tick();
      expect(settings.auditioningNew, isFalse);
      expect(sounding(), 0);
      expect(engine.snapshot().instruments.patches[0], pad);
      expect(settings.confirmed.byId('recalled'), isNotNull);
    });

    test('says why it cannot play', () async {
      expect(
        settings.auditionNew(patch('theremin'), note: 60),
        NewAudition.refused,
      );
      looperEngine.monitorMuteResult = le.EngineResult.invalid;
      expect(
        settings.auditionNew(patch('lead'), note: 60),
        NewAudition.refused,
      );
      expect(settings.auditioningNew, isFalse);
      expect(instruments.newAuditionSlot, isNull);
      expect(sounding(), 0);
      looperEngine.monitorMuteResult = le.EngineResult.ok;
      expect(settings.confirmed, const InstrumentsWorkingCopy());
    });
  });

  test('a refused level is reported, and Hear live is not switched on at '
      'unity', () async {
    store.failing.add('mix_settings');
    final added = await settings.add(soundId: 'pad', name: 'Pad');
    expect(added.outcome!.isOk, isTrue);
    expect(added.hearLive!.isOk, isFalse);
    expect(looper.monitorMode(kInstrumentSourceBase), MonitorMode.off);
    expect(
      await SettingsRepository(store: store)
          .loadMonitorInputMode(kInstrumentSourceBase),
      isNull,
    );
  });

  test('Hear live is not reported as started when the engine refuses it or '
      'the saved monitors were never restored', () async {
    looperEngine.monitorMuteResult = le.EngineResult.invalid;
    final refused = await settings.add(soundId: 'pad', name: 'Pad');
    expect(refused.outcome!.isOk, isTrue);
    expect(refused.hearLive!.isOk, isFalse);
    looperEngine.monitorMuteResult = le.EngineResult.ok;
    fx.inputRestoreFailed = true;
    final unsaved = await settings.add(soundId: 'pad', name: 'Pad 2');
    expect(unsaved.hearLive!.isOk, isFalse);
    expect(
      await SettingsRepository(store: store).loadMonitorInputMode(33),
      isNull,
    );
  });

  test('a new instrument starts from a clean monitor, whatever its slot '
      'held', () async {
    const source = kInstrumentSourceBase;
    final saved = SettingsRepository(store: store);
    looper
      ..setMonitorMute(input: source, muted: true)
      ..setMonitorEffects(
        input: source,
        effects: [BuiltInEffect(type: TrackEffectType.reverb)],
      );
    await fx.saveConfirmed(
      const FxAddress(stage: FxStage.input, index: source),
      saved,
    );
    final added = await settings.add(soundId: 'pad', name: 'Pad');
    expect(stored().byId('id0')!.slot, 0);
    expect(added.hearLive!.isOk, isTrue);
    expect(looper.monitorMuted(source), isFalse);
    expect(looper.monitorEffects(source), isEmpty);
    expect(await saved.loadMonitorMute(source), isFalse);
    expect(
      decodeFxChain(await saved.loadMonitorEffects(source)).entries,
      isEmpty,
    );
  });

  test(
    'a ninth instrument is refused with the reason, nothing written',
    () async {
      for (var n = 0; n < 8; n++) {
        await settings.add(soundId: 'keys', name: 'K$n');
      }
      final before = store.values[key];
      final result = await settings.add(soundId: 'pad', name: 'Nine');
      expect(result.refusal, AddRefusal.full);
      expect(result.outcome, isNull);
      expect(store.values[key], before);
    },
  );

  test(
    'Listen then Apply stores the sound; Cancel sends the saved one back',
    () async {
      await settings.add(soundId: 'pad', name: 'Pad');
      instruments.listen('id0', patch('lead'));
      expect(engine.snapshot().instruments.patches[0], lead);
      expect(stored().byId('id0')!.soundId, 'pad');
      instruments.cancelAudition('id0');
      expect(engine.snapshot().instruments.patches[0], pad);

      instruments.listen('id0', patch('lead'));
      await settings.chooseSound('id0', 'lead');
      expect(stored().byId('id0')!.soundId, 'lead');
      expect(stored().byId('id0')!.params, [72, 2, 25]);
      expect(instruments.state.auditions, isEmpty);
      expect(
        (await settings.chooseSound('id0', 'kazoo')).status,
        SettingStatus.rejected,
      );
    },
  );

  test('a parameter draft is audible but stored only when committed', () async {
    await settings.add(soundId: 'pad', name: 'Pad');
    final before = store.values[key];
    instruments.setParamDraft('id0', 1, 5);
    expect(engine.simulatedParams(0), [42, 5, 72]);
    expect(store.values[key], before);
    await settings.commitParams('id0');
    expect(stored().byId('id0')!.params, [42, 5, 72]);
    expect(instruments.state.drafts, isEmpty);
    expect((await settings.commitParams('id0')).isOk, isTrue);
  });

  group('a Live device preset (SEG-109)', () {
    /// A Drift sound: every parameter the engine takes, each at its lowest.
    AbletonSound drift({String preset = 'Bass One'}) => AbletonSound(
      device: 'Drift',
      presetName: preset,
      values: {
        for (final p in instruments.parametersOfDevice('Drift')) p.name: p.min,
        // Kept as the preset stores it, never edited.
        'Global_SerialNumber': 0,
      },
    );

    test('adds an instrument playing every value of the preset, stored as '
        'the values, not the file', () async {
      final sound = drift();
      final result = await settings.addAbletonPreset(
        sound: sound,
        name: 'Bass One',
      );
      expect(result.outcome!.isOk, isTrue);
      expect(result.hearLive!.isOk, isTrue);
      final added = stored().byId('id0')!;
      expect(added.sound, sound);
      expect((jsonDecode(store.values[key]! as String) as Map)['instruments'], [
        containsPair('ableton', sound.toJson()),
      ]);
      expect(engine.simulatedDevice(0), InstrumentDevice.drift);
      expect(engine.simulatedDeviceValues(0), hasLength(80));
      expect(instruments.state.unavailable, isEmpty);
    });

    test(
      'one this build cannot play is refused, and nothing is added',
      () async {
        for (final sound in [
          const AbletonSound(device: 'Drift', presetName: 'Short', values: {}),
          AbletonSound(
            device: 'A device this build lacks',
            presetName: 'X',
            values: drift().values,
          ),
        ]) {
          final result = await settings.addAbletonPreset(
            sound: sound,
            name: 'X',
          );
          expect(result.outcome!.status, SettingStatus.rejected);
          expect(result.refusal, isNull);
        }
        expect(store.values.keys.where((k) => k == key), isEmpty);
      },
    );

    test('choosing a preset replaces a patch with every value, and a patch '
        'replaces the device', () async {
      await settings.add(soundId: 'pad', name: 'Pad');
      final sound = drift();
      expect((await settings.chooseAbletonPreset('id0', sound)).isOk, isTrue);
      expect(stored().byId('id0')!.sound, sound);
      expect(engine.snapshot().instruments.patches[0], -1);
      expect(engine.simulatedDevice(0), InstrumentDevice.drift);
      expect(
        (await settings.chooseAbletonPreset(
          'id0',
          const AbletonSound(device: 'Drift', presetName: 'X', values: {}),
        )).status,
        SettingStatus.rejected,
      );
      expect(stored().byId('id0')!.sound, sound);
      await settings.chooseSound('id0', 'pad');
      expect(stored().byId('id0')!.sound, isA<PatchSound>());
      expect(engine.simulatedDevice(0), isNull);
      expect(engine.snapshot().instruments.patches[0], pad);
    });

    test('a device parameter draft is heard at once, stored only when '
        'committed, and settled to its range', () async {
      await settings.addAbletonPreset(sound: drift(), name: 'Bass');
      final before = store.values[key];
      final names = instruments
          .parametersOfDevice('Drift')
          .map((p) => p.name)
          .toList();
      final frequency = names.indexOf('Filter_Frequency');
      final top = instruments.parametersOfDevice('Drift')[frequency].max;
      expect(
        settings.setDeviceParam('id0', 'Filter_Frequency', top * 2),
        EngineResult.ok,
      );
      await tick();
      expect(engine.simulatedDeviceValues(0)[frequency], top);
      expect(store.values[key], before);
      expect(
        settings.setDeviceParam('id0', 'No_Such_Parameter', 1),
        EngineResult.invalid,
      );
      expect((await settings.commitParams('id0')).isOk, isTrue);
      final saved = stored().byId('id0')!.sound as AbletonSound;
      expect(saved.values['Filter_Frequency'], top);
      expect(saved.presetName, 'Bass One');
      expect(instruments.state.deviceDrafts, isEmpty);
      // A patch's draft is refused on a device instrument.
      expect(instruments.setParamDraft('id0', 0, 5), isNot(EngineResult.ok));
    });

    test(
      'a stored device this build lacks loads as unavailable and is kept',
      () async {
        await settings.close();
        const lacking = AbletonSound(
          device: 'A device this build lacks',
          presetName: 'Glass',
          values: {'Volume': 0.5},
        );
        store.values[key] = jsonEncode(
          const InstrumentsWorkingCopy(
            instruments: [
              Instrument(id: 'old', slot: 1, name: 'Glass', sound: lacking),
            ],
          ).toJson(),
        );
        settings = build();
        await settings.load();
        await tick();
        expect(settings.owner.ready, isTrue);
        expect(instruments.state.unavailable, {'old'});
        expect(engine.simulatedDevice(1), isNull);
        expect(settings.confirmed.byId('old')!.sound, lacking);
      },
    );
  });

  test('rename, MIDI input and computer keys are stored', () async {
    await settings.add(soundId: 'pad', name: 'Pad');
    await settings.rename('id0', 'Strings');
    await settings.setMidiInput(
      'id0',
      const MidiNoteInput(enabled: true, deviceId: 'kb', channel: 2),
    );
    await settings.setComputerKeys('id0', const ComputerKeys(enabled: true));
    final saved = stored().byId('id0')!;
    expect(saved.name, 'Strings');
    expect(saved.midi.channel, 2);
    expect(saved.keys.enabled, isTrue);
    expect((await settings.rename('nobody', 'X')).isOk, isTrue);
    expect(stored().instruments, hasLength(1));
  });

  test('a restart loads the stored definitions into the engine', () async {
    await settings.add(soundId: 'pad', name: 'Pad');
    await settings.close();
    engine
      ..stop()
      ..start(engine.defaultConfig); // a fresh synth
    settings = build();
    await settings.load();
    await tick();
    expect(settings.confirmed.byId('id0')!.name, 'Pad');
    expect(engine.snapshot().instruments.patches[0], pad);
  });

  test('a stored sound this build lacks loads as unavailable', () async {
    await settings.close();
    store.values[key] = jsonEncode(
      const InstrumentsWorkingCopy(
        instruments: [
          Instrument(
            id: 'old',
            slot: 2,
            name: 'Theremin',
            sound: PatchSound(id: 'theremin', params: [1, 2, 3]),
            midi: MidiNoteInput(enabled: true, deviceId: 'kb'),
          ),
        ],
      ).toJson(),
    );
    settings = build();
    await settings.load();
    await tick();
    expect(settings.owner.ready, isTrue);
    expect(instruments.state.unavailable, {'old'});
    expect(engine.snapshot().instruments.patches[2], -1);
    expect(settings.confirmed.byId('old')!.midi.enabled, isTrue);
  });

  test('an unreadable record asks for recovery instead of loading', () async {
    await settings.close();
    store.values[key] = '{"version": 99}';
    settings = build();
    await settings.load();
    expect(settings.owner.ready, isFalse);
  });

  test('a recall that cannot be valid after a failed load is refused before '
      'it is stored, and the recovery stands', () async {
    await settings.close();
    const unreadable = '{"version": 99}';
    store.values[key] = unreadable;
    settings = build();
    final failures = <SettingOutcome>[];
    final listening = settings.owner.failures.listen(failures.add);
    addTearDown(listening.cancel);
    await settings.load();
    expect(settings.owner.ready, isFalse);
    expect(failures.last.status, SettingStatus.recoveryRequired);

    // Parameters out of range.
    const invalid = InstrumentsWorkingCopy(
      instruments: [
        Instrument(
          id: 'a',
          slot: 0,
          name: 'Pad',
          sound: PatchSound(id: 'pad', params: [200, 0, 0]),
        ),
      ],
    );
    await expectLater(
      settings.owner.runExclusive(() => settings.installSession(invalid)),
      throwsArgumentError,
    );

    expect(store.values[key], unreadable);
    expect(settings.owner.ready, isFalse);
    expect(failures.last.status, SettingStatus.recoveryRequired);
    expect(engine.snapshot().instruments.patches[0], -1);
  });

  test('a recall the engine refuses after a failed load keeps the recovery '
      'and leaves the stored record untouched', () async {
    await settings.add(soundId: 'pad', name: 'Pad');
    final record = store.values[key];
    await settings.close();
    final refusing = _RefusingInstruments(
      engine: engine,
      snapshots: const Stream.empty(),
      midiCaptures: OpenMidiCaptures(),
    )..refuse = true;
    addTearDown(refusing.dispose);
    settings = InstrumentSettings(
      log: silentLog,
      looper: looper,
      instruments: refusing,
      settings: SettingsRepository(store: store),
      mix: mix,
      fxPersistence: fx,
    );
    final failures = <SettingOutcome>[];
    final listening = settings.owner.failures.listen(failures.add);
    addTearDown(listening.cancel);
    // The boot load: the engine refuses the stored instruments.
    await settings.load();
    expect(settings.owner.ready, isFalse);
    expect(failures.last.status, SettingStatus.recoveryRequired);

    final recalled = InstrumentsWorkingCopy(
      instruments: [
        Instrument(
          id: 'r0',
          slot: 1,
          name: 'Keys',
          sound: PatchSound(
            id: 'keys',
            params: refusing.soundDefaults('keys')!,
          ),
        ),
      ],
    );
    await expectLater(
      settings.owner.runExclusive(() => settings.installSession(recalled)),
      throwsStateError,
    );

    expect(store.values[key], record);
    expect(settings.owner.ready, isFalse);
    expect(failures.last.status, SettingStatus.recoveryRequired);
    expect(looper.isSource(kInstrumentSourceBase + 1), isFalse);
  });

  test('Save as sound keeps all a rack plays, under its own name', () async {
    const sound = AbletonSound(
      device: 'DrumGroupDevice',
      presetName: 'Kit',
      values: {},
      effects: [
        AbletonEffect(device: 'Reverb', values: {'DryWet': 0.5}),
      ],
      chains: [
        AbletonChain(
          sound: AbletonSound(device: 'Drift', presetName: 'Kick', values: {}),
          pad: ChainPad(note: 36, plays: 60),
          sends: [0.5],
        ),
      ],
      returns: [AbletonReturn()],
    );
    expect(await settings.saveSound(name: 'My kit', sound: sound), isTrue);
    final saved = settings.savedSounds.single.sound;
    expect(saved, sound.named('My kit'));
    expect(saved.chains, sound.chains);
    expect(saved.returns, sound.returns);
  });

  test('two quick Save as sound taps keep both copies', () async {
    const sound = AbletonSound(device: 'Drift', presetName: 'Pad', values: {});
    final gate = store.hold('instruments.saved_sounds');
    final first = settings.saveSound(name: 'Pad', sound: sound);
    await store.reached['instruments.saved_sounds']!.future;
    final second = settings.saveSound(name: 'Pad', sound: sound);
    gate.complete();
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect([for (final s in settings.savedSounds) s.name], ['Pad', 'Pad 2']);
  });

  group('remove', () {
    /// Routes [channel]'s first lane to [input], through the mix.
    Future<void> routeFirstLane(int channel, int input) async {
      final current = looper.mixSettingsSnapshot.laneInputs[(channel, 0)] ?? 0;
      if (current >= 0) {
        await mix.setRecordingInput(
          channel: channel,
          input: current,
          selected: false,
        );
      }
      final routed = await mix.setRecordingInput(
        channel: channel,
        input: input,
        selected: true,
      );
      expect(routed.isOk, isTrue);
      expect(looper.mixSettingsSnapshot.laneInputs[(channel, 0)], input);
    }

    EngineSnapshot routed({
      required int input,
      le.TrackState state = le.TrackState.playing,
      int length = 4,
    }) => looperEngine.nextSnapshot.copyWith(
      tracks: [
        TrackSnapshot(
          state: state,
          volume: 1,
          muted: false,
          lengthFrames: length,
          undoDepth: 0,
          rms: 0,
          peak: 0,
          lanes: [
            LaneSnapshot(
              inputChannel: input,
              outputMask: 3,
              volume: 1,
              muted: false,
              lengthFrames: length,
              rms: 0,
              peak: 0,
            ),
          ],
        ),
        for (var t = 1; t < 8; t++) const TrackSnapshot.empty(),
      ],
    );

    test('is refused while a track captures from the instrument', () async {
      await settings.add(soundId: 'pad', name: 'Pad');
      await routeFirstLane(0, 32);
      looperEngine.nextSnapshot = routed(
        input: 32,
        state: le.TrackState.recording,
      );
      final result = await settings.remove('id0');
      expect(result.refusal, RemoveRefusal.capturing);
      expect(stored().byId('id0'), isNotNull);
      expect((await settings.remove('nobody')).refusal, RemoveRefusal.unknown);
    });

    test('keeps a tombstone while recorded material names it', () async {
      await settings.add(soundId: 'pad', name: 'Pad');
      await routeFirstLane(0, 32);
      expect(looper.record(), EngineResult.ok);
      looperEngine.nextSnapshot = routed(input: 32);
      expect(looper.holdsMaterialFrom(32), isTrue);
      final result = await settings.remove('id0');
      expect(result.outcome!.isOk, isTrue);
      expect(stored().instruments, isEmpty);
      expect(stored().tombstones, const [Tombstone(slot: 0, name: 'Pad')]);
      expect(engine.snapshot().instruments.patches[0], -1);
    });

    test('leaves no tombstone when nothing was recorded from it', () async {
      await settings.add(soundId: 'pad', name: 'Pad');
      looperEngine.nextSnapshot = routed(input: 0); // another source
      await settings.remove('id0');
      expect(stored().tombstones, isEmpty);
    });

    group('with its take on track 2 and an empty track 3 routed to it', () {
      const source = kInstrumentSourceBase;

      EngineSnapshot rig() => looperEngine.nextSnapshot.copyWith(
        tracks: [
          const TrackSnapshot.empty(),
          const TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 4,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            lanes: [
              LaneSnapshot(
                inputChannel: source,
                outputMask: 3,
                volume: 1,
                muted: false,
                lengthFrames: 4,
                rms: 0,
                peak: 0,
              ),
            ],
          ),
          for (var t = 2; t < 8; t++) const TrackSnapshot.empty(),
        ],
      );

      setUp(() async {
        await settings.add(soundId: 'keys', name: 'Electric keys');
        for (final channel in [1, 2]) {
          await routeFirstLane(channel, source);
        }
        await mix.setInputPan(input: source, pan: .3);
        expect(looper.record(channel: 1), EngineResult.ok);
        looperEngine.nextSnapshot = rig();
      });

      /// Track 2's take is cleared.
      void clearTake() =>
          looperEngine.nextSnapshot = looperEngine.nextSnapshot.copyWith(
            tracks: List.generate(8, (_) => const TrackSnapshot.empty()),
          );

      bool routes(int channel) => looper.mixSettingsSnapshot.laneInputs.entries
          .any((e) => e.key.$1 == channel && e.value == source);

      test('remove keeps that route, labelled, and clears track 3', () async {
        final binding = readControlRig(looper);
        expect(
          binding.valueResolves(const InstrumentLevelTarget('id0')),
          isTrue,
        );
        final result = await settings.remove('id0');
        expect(result.outcome!.isOk, isTrue);
        expect(routes(1), isTrue);
        expect(routes(2), isFalse);
        expect(
          looper.mixSettingsSnapshot.monitorLevels.containsKey(source),
          isFalse,
        );
        expect(looper.inputSetup.pan.containsKey(source), isFalse);
        expect(looper.monitorMode(source), MonitorMode.off);
        expect(stored().tombstones, const [
          Tombstone(slot: 0, name: 'Electric keys'),
        ]);
        expect(looper.isSource(source), isFalse);
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        expect(
          l10n.inputName(const {}, source, sources: looper.state.liveSources),
          'Removed instrument (Electric keys)',
        );
      });

      test('a new instrument does not take the slot while track 2 routes '
          'it', () async {
        await settings.remove('id0');
        final added = await settings.add(soundId: 'keys', name: 'Keys');
        expect(added.outcome!.isOk, isTrue);
        expect(stored().byId('id1')!.slot, 1);
        expect(looper.isSource(source), isFalse);
        // Unrouted, the take still names it: the slot stays reserved.
        final cleared = await mix.setRecordingInput(
          channel: 1,
          input: source,
          selected: false,
        );
        expect(cleared.isOk, isTrue);
        await settings.add(soundId: 'pad', name: 'Pad');
        expect(stored().byId('id2')!.slot, 2);
        // Once the take is cleared too, nothing names it: the slot is free.
        clearTake();
        await settings.add(soundId: 'pad', name: 'Pad');
        expect(stored().byId('id3')!.slot, 0);
        expect(stored().tombstones, isEmpty);
      });

      test('a failed write of the definitions leaves the instrument, its '
          'routes, level, pan and Hear live as they were', () async {
        final before = looper.mixSettingsSnapshot;
        store.failing.add(key);
        final result = await settings.remove('id0');
        expect(result.outcome!.isOk, isFalse);
        expect(settings.confirmed.byId('id0'), isNotNull);
        expect(looper.isSource(source), isTrue);
        expect(looper.mixSettingsSnapshot.laneInputs, before.laneInputs);
        expect(looper.mixSettingsSnapshot.monitorLevels[source], .75);
        expect(looper.inputSetup.pan[source], .3);
        expect(looper.monitorMode(source), MonitorMode.on);
        expect(
          await SettingsRepository(store: store).loadMonitorInputMode(source),
          'on',
        );
      });

      test("a binding on the removed instrument's level is unavailable and "
          'never moves to a new instrument of the same sound', () async {
        const binding = InstrumentLevelTarget('id0');
        await settings.remove('id0');
        expect(readControlRig(looper).valueResolves(binding), isFalse);
        expect((await mix.setControllerValues({binding: .5})).isOk, isFalse);
        await mix.setRecordingInput(channel: 1, input: source, selected: false);
        clearTake();
        await settings.add(soundId: 'keys', name: 'Electric keys');
        expect(stored().byId('id1')!.slot, 0);
        final rig = readControlRig(looper);
        expect(rig.valueResolves(binding), isFalse);
        expect(rig.valueResolves(const InstrumentLevelTarget('id1')), isTrue);
      });
    });

    test('a take recorded from it keeps its label and its slot after its '
        "track's input moves to a jack", () async {
      const source = kInstrumentSourceBase;
      looperEngine.nextSnapshot = looperEngine.nextSnapshot.copyWith(
        inputChannels: 2,
      );
      await settings.add(soundId: 'keys', name: 'Electric keys');
      await routeFirstLane(0, source);
      expect(looper.record(), EngineResult.ok);
      await routeFirstLane(0, 1);
      looperEngine.nextSnapshot = routed(input: 1);
      expect(looper.mixSettingsSnapshot.laneInputs.values, isNot(contains(32)));
      expect(looper.state.tracks[0].lanes.first.recordedInput, source);

      final result = await settings.remove('id0');
      expect(result.refusal, isNull);
      expect(stored().tombstones, const [
        Tombstone(slot: 0, name: 'Electric keys'),
      ]);
      await settings.add(soundId: 'keys', name: 'Keys');
      expect(stored().byId('id1')!.slot, 1);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        l10n.inputName(
          const {},
          looper.state.tracks[0].lanes.first.recordedInput,
          sources: looper.state.liveSources,
        ),
        'Removed instrument (Electric keys)',
      );
    });

    test(
      'Hear live is saved and followed by the monitor owner; removal '
      'forgets it, so the next instrument in the slot starts clean',
      () async {
        const source = kInstrumentSourceBase;
        final saved = SettingsRepository(store: store);
        MonitorCubit monitors() => MonitorCubit(
          repository: looper,
          settings: saved,
          mixSettings: mix,
          fxPersistence: fx,
        );
        final cubit = monitors();
        addTearDown(cubit.close);
        await cubit.load();

        await settings.add(soundId: 'keys', name: 'Electric keys');
        await pumpEventQueue();
        expect(cubit.state.forInput(source).mode, MonitorMode.on);
        expect(cubit.state.forInput(source).outputMask, 0x3);
        expect(cubit.state.forInput(source).volume, kNewInstrumentLevel);
        cubit.addEffect(source, type: TrackEffectType.reverb);
        await pumpEventQueue();
        await fx.flush();
        expect(await saved.loadMonitorEffects(source), isNotNull);

        await settings.remove('id0');
        await pumpEventQueue();
        await fx.flush();
        expect(cubit.state.hasInput(source), isFalse);
        expect(looper.hasMonitor(source), isFalse);
        expect(await saved.loadMonitorInputMode(source), isNull);
        expect(await saved.loadMonitorOutput(source), isNull);
        expect(await saved.loadMonitorEffects(source), isNull);
        expect(await saved.loadMonitorVolume(source), isNull);

        // A restart restores nothing for the slot.
        final restarted = monitors();
        addTearDown(restarted.close);
        await restarted.load();
        expect(restarted.state.hasInput(source), isFalse);
      },
    );

    test(
      'a track armed on it while the write waits refuses the removal',
      () async {
        await settings.add(soundId: 'pad', name: 'Pad');
        await routeFirstLane(0, 32);
        final gate = store.hold(key);
        final renaming = settings.rename('id0', 'Strings');
        await store.reached[key]!.future;
        final removing = settings.remove('id0');
        looperEngine.nextSnapshot = routed(
          input: 32,
          state: le.TrackState.recording,
        );
        gate.complete();
        await renaming;
        final result = await removing;
        expect(result.refusal, RemoveRefusal.capturing);
        expect(stored().byId('id0'), isNotNull);
        expect(looper.isSource(32), isTrue);
      },
    );

    test('a slot that could not be retired is retried by the next add, and '
        'the monitor owner never saves it again', () async {
      const source = kInstrumentSourceBase;
      final saved = SettingsRepository(store: store);
      final cubit = MonitorCubit(
        repository: looper,
        settings: saved,
        mixSettings: mix,
        fxPersistence: fx,
      );
      addTearDown(cubit.close);
      await cubit.load();
      await settings.add(soundId: 'pad', name: 'Pad');
      store.failOnce.add('mix_settings');
      expect((await settings.remove('id0')).refusal, RemoveRefusal.notCleared);
      await pumpEventQueue();
      await fx.flush();
      expect(
        looper.mixSettingsSnapshot.monitorLevels[source],
        kNewInstrumentLevel,
      );
      expect(stored().tombstones.single.slot, 0);
      expect(cubit.state.hasInput(source), isFalse);
      expect(await saved.loadMonitorInputMode(source), isNull);

      store.failing.clear();
      final added = await settings.add(soundId: 'keys', name: 'Keys');
      expect(stored().byId('id1')!.slot, 0);
      expect(stored().tombstones, isEmpty);
      expect(added.hearLive!.isOk, isTrue);
    });

    test('a saved monitor that could not be forgotten keeps the label until '
        'a retry forgets it', () async {
      const source = kInstrumentSourceBase;
      final saved = SettingsRepository(store: store);
      await settings.add(soundId: 'pad', name: 'Pad');
      store.failing.add('monitor_fx.$source');
      expect((await settings.remove('id0')).refusal, RemoveRefusal.notCleared);
      await settings.add(soundId: 'keys', name: 'Keys');
      expect(stored().byId('id1')!.slot, 1);
      expect(stored().tombstones.single.slot, 0);
      store.failing.clear();
      await settings.add(soundId: 'pad', name: 'Pad 2');
      expect(stored().byId('id2')!.slot, 0);
      expect(stored().tombstones, isEmpty);
      expect(await saved.loadMonitorInputMode(source), 'on');
    });

    test(
      'an add while a removal is retiring the slot takes another slot',
      () async {
        await settings.add(soundId: 'pad', name: 'Pad');
        final gate = store.hold('monitor_fx.32');
        final removing = settings.remove('id0');
        await store.reached['monitor_fx.32']!.future;
        final added = await settings.add(soundId: 'keys', name: 'Keys');
        expect(stored().byId('id1')!.slot, 1);
        expect(added.hearLive!.isOk, isTrue);
        gate.complete();
        expect((await removing).refusal, isNull);
        expect(stored().tombstones, isEmpty);
        expect(looper.monitorMode(33), MonitorMode.on);
      },
    );

    test(
      'an engine that refuses to clear the monitor keeps it and the label',
      () async {
        const source = kInstrumentSourceBase;
        await settings.add(soundId: 'pad', name: 'Pad');
        looperEngine.monitorMuteResult = le.EngineResult.invalid;
        expect(
          (await settings.remove('id0')).refusal,
          RemoveRefusal.notCleared,
        );
        expect(looper.hasMonitor(source), isTrue);
        expect(stored().tombstones.single.slot, 0);
        looperEngine.monitorMuteResult = le.EngineResult.ok;
        await settings.add(soundId: 'keys', name: 'Keys');
        expect(stored().byId('id1')!.slot, 0);
      },
    );

    test('a recall that gives the slot to its own instrument while the '
        'removal retires it keeps that instrument and its monitor', () async {
      const source = kInstrumentSourceBase;
      await settings.add(soundId: 'pad', name: 'Pad');
      // The removal waits in the mix's write, after its label is stored.
      final gate = store.hold('mix_settings');
      final removing = settings.remove('id0');
      await store.reached['mix_settings']!.future;
      final recalled = InstrumentsWorkingCopy(
        instruments: [
          Instrument(
            id: 'r0',
            slot: 0,
            name: 'Keys',
            sound: PatchSound(
              id: 'keys',
              params: instruments.soundDefaults('keys')!,
            ),
          ),
        ],
      );
      await settings.owner.runExclusive(
        () => settings.installSession(recalled),
      );
      expect(
        looper.setMonitorInputMode(input: source, mode: MonitorMode.on).isOk,
        isTrue,
      );
      gate.complete();
      final result = await removing;

      expect(result.refusal, isNull);
      expect(settings.confirmed, recalled);
      expect(stored(), recalled);
      expect(looper.isSource(source), isTrue);
      expect(looper.monitorMode(source), MonitorMode.on);
    });

    test(
      "dropping a label never supersedes the player's queued edit",
      () async {
        await settings.add(soundId: 'pad', name: 'Pad');
        await settings.add(soundId: 'keys', name: 'Keys');
        final retiring = store.hold('monitor_fx.32');
        final removing = settings.remove('id0');
        await store.reached['monitor_fx.32']!.future;
        final writing = store.hold(key);
        final first = settings.rename('id1', 'X');
        await store.reached[key]!.future;
        final queued = settings.rename('id1', 'Y');
        retiring.complete();
        await pumpEventQueue();
        writing.complete();
        await first;
        expect((await queued).isOk, isTrue);
        expect((await removing).refusal, isNull);
        expect(stored().byId('id1')!.name, 'Y');
        expect(stored().tombstones, isEmpty);
      },
    );
  });
}
