import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/track_effects.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show FxOwner, FxRecipe, NativeStorageIo, PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

const _chain = FxChainTarget(FxAddress(stage: FxStage.track));
const _slot = FxSlotTarget(
  address: FxAddress(stage: FxStage.track),
  slotId: 'drive',
);
const _param = FxParamTarget(
  address: FxAddress(stage: FxStage.track),
  slotId: 'drive',
  param: 0,
);

/// A Drum Rack Reverb's ER room on track 0: positions 4 to 18 of the kind's
/// 19, shown as the rack's 15 rooms.
const _room = FxParamTarget(
  address: FxAddress(stage: FxStage.track),
  slotId: 'reverb',
  param: 2,
);

/// On its sixth room, position 9.
BuiltInEffect _reverb() => fxModuleEntry(
  kFxModules.firstWhere((m) => m.name == 'Reverb'),
  const FxPreset(
    family: 'Drum Rack',
    name: 'p',
    id: 'p',
    type: 0,
    params: {'Rev ER': 5 / 14},
  ),
).copyWith(slotId: 'reverb');

const _midFreq = FxParamTarget(
  address: FxAddress(stage: FxStage.track),
  slotId: 'eq',
  param: 15,
);
const _midGain = FxParamTarget(
  address: FxAddress(stage: FxStage.track),
  slotId: 'eq',
  param: 7,
);

/// The Dub Rack's EQ, whose Mid Freq sets its Mid Gain.
BuiltInEffect _dubEq() => fxModuleEntry(
  kFxModules.firstWhere((m) => m.name == 'Parametric EQ'),
  const FxPreset(family: 'Dub Rack', name: 'p', id: 'p', type: 0, params: {}),
).copyWith(slotId: 'eq');

double _eqRow(LooperRepository looper, FxParamTarget target) =>
    (looper.trackEffects(0).single as BuiltInEffect).params[target.param];

/// The position track 0's Reverb plays, of the kind's 19.
double _roomPosition(LooperRepository looper) =>
    looper
        .trackEffects(0)
        .whereType<BuiltInEffect>()
        .firstWhere((e) => e.slotId == 'reverb')
        .params[2] *
    18;

/// A voice's scale interval of a Harmonizer on track 0, which the rack editor
/// hides while the Harmonizer is in Auto.
final FxParamTarget _interval = FxParamTarget(
  address: const FxAddress(stage: FxStage.track),
  slotId: 'harmonizer',
  param: TrackEffectType.harmonizer.params.indexWhere(
    (p) => p.key == 'voice_1_interval',
  ),
);

/// In Auto.
BuiltInEffect _harmonizer() => BuiltInEffect(
  type: TrackEffectType.harmonizer,
  slotId: 'harmonizer',
  params: [
    0,
    ...BuiltInEffect(type: TrackEffectType.harmonizer).params.skip(1),
  ],
);

/// The position that interval holds, of 14.
double _intervalPosition(LooperRepository looper) =>
    (looper.trackEffects(0).single as BuiltInEffect).params[_interval.param] *
    13;

class _RefusingEngine extends PumpedNativeEngine {
  int taps = 0;
  @override
  le.EngineResult tapTempo() {
    taps++;
    return super.tapTempo();
  }

  bool refuseRecipes = false;
  int refused = 0;

  @override
  le.EngineResult setFxRecipe({
    required FxOwner owner,
    required FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) {
    if (refuseRecipes) {
      refused++;
      return le.EngineResult.notReady;
    }
    return super.setFxRecipe(
      owner: owner,
      recipe: recipe,
      revision: revision,
      channel: channel,
      lane: lane,
    );
  }
}

class _Store extends FakeKeyValueStore {
  bool failSetup = false;
  bool failMidi = false;
  bool failMix = false;
  bool failFx = false;
  int failMixWrites = 0;
  Completer<void>? fxGate;
  Completer<void>? mixGate;
  Completer<void>? monitorModeGate;
  Completer<void>? monitorFxGate;
  @override
  Future<void> setString(String key, String value) async {
    if (key == 'mix_settings' && (failMix || failMixWrites > 0)) {
      if (failMixWrites > 0) failMixWrites--;
      throw StateError('mix storage refused');
    }
    if (key == 'mix_settings') await mixGate?.future;
    if (key.startsWith('track_fx_chain.')) await fxGate?.future;
    if (key.startsWith('track_fx_chain.') && failFx) {
      throw StateError('FX storage refused');
    }
    if (key == 'monitor_input_mode.0') await monitorModeGate?.future;
    if (key == 'monitor_fx.0') await monitorFxGate?.future;
    if (key == 'midi.configuration' && failMidi) {
      throw StateError('MIDI storage refused');
    }
    if (key == 'pedal.setup' && failSetup) {
      throw StateError('setup storage refused');
    }
    await super.setString(key, value);
  }
}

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
  void push(RawControllerInput input, {int? timestampMicros}) => inputs.add(
    MidiInputMessage(session, input, timestampMicros: timestampMicros),
  );
  @override
  Future<void> dispose() async {
    await inputs.close();
    await super.dispose();
  }
}

class _Rig {
  new(
    this.clock,
    this.engine,
    this.looper,
    ExternalJackSetup setup, {
    bool initialOn = false,
    String? initialMidiRaw,
  }) {
    if (initialMidiRaw != null) {
      store.values['midi.configuration'] = initialMidiRaw;
    }
    store.values['pedal.setup'] = const PedalSetup()
        .copyWith(
          external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: setup})
              .withLogicalOn(
                const PedalCtrlInput(PedalCtrlJack.ctrl1, PedalCtrlContact.tip),
                on: initialOn,
              ),
        )
        .encode();
    settings = SettingsRepository(store: store);
    midi = _Midi(settings);
    mix = MixSettingsCoordinator(
      log: silentLog,
      repository: looper,
      persistence: SettingsMixPersistence(settings),
      device: () => 'dispatch test rig',
    );
    pedal = PedalRepository(link, clock: () => clock.elapsed);
    controller = ControllerRepository(sources: [ConsoleCtrlSource(pedal)]);
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    fx = FxChainPersistence(looper: looper);
    final ownedFade = testFadeSettings();
    cubit = ControlCubit(
      log: silentLog,
      looper: looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: mix,
      fxPersistence: fx,
      midiDevices: midi,
      midiClock: () => clock.elapsed,
      controller: controller,
      takeLocked: () => powerOffUp,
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
      sessions: SessionControls()
        ..commands.listen((command) {
          if (command is NewSessionCommand) newLoops++;
          if (command is SaveSessionCommand) saves++;
        }),
    );
    link.hello();
    unawaited(cubit.load());
    clock.flushMicrotasks();
  }
  final FakeAsync clock;
  final PumpedNativeEngine engine;
  final LooperRepository looper;
  final store = _Store();
  final link = FakePedalLink();
  late final _Midi midi;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final PedalRepository pedal;
  late final ControllerRepository controller;
  late final PerformanceRepository performance;
  late final ControlCubit cubit;
  late final FxChainPersistence fx;

  /// The power-off route is up: takes are locked.
  bool powerOffUp = false;

  /// How often the session layer was asked for a New session and for a Save.
  int newLoops = 0;
  int saves = 0;

  void bindMidi({
    int id = 21,
    String? target,
    double low = 0,
    double high = 1,
    List<MidiControl>? controls,
    MidiProtocol protocol = MidiProtocol.standard,
    MidiBehavior behavior = MidiBehavior.momentary,
  }) {
    final owner = Object();
    cubit.beginMidiEdit(device: 'test-midi', owner: owner);
    unawaited(
      cubit
          .saveMidiMapping(
            MidiMapping(
              id: 'draft',
              source: MidiSource(
                device: 'test-midi',
                protocol: protocol,
                kind: ControllerSourceKind.midiCc,
                number: id,
              ),
              behavior: behavior,
              controls:
                  controls ??
                  [
                    MidiParameterControl(
                      key: target ?? _chain.canonicalString(),
                      low: switch (ControlValueTarget.tryParse(target ?? '')) {
                        final MixValueTarget mix => mix.fromDomain(low),
                        _ => low,
                      },
                      high: switch (ControlValueTarget.tryParse(target ?? '')) {
                        final MixValueTarget mix => mix.fromDomain(high),
                        _ => high,
                      },
                    ),
                  ],
            ),
            owner: owner,
            create: true,
          )
          .then((result) {
            expect(result.saved, isTrue);
            cubit.endMidiEdit(owner);
          }),
    );
    clock.flushMicrotasks();
    settle();
  }

  void midiValue(int value, {int id = 21}) {
    midi.push(
      RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: id,
        value: value,
      ),
    );
    clock.flushMicrotasks();
    settle();
  }

  void sample(
    int value, {
    PedalCtrlKind kind = PedalCtrlKind.switchPedal,
    PedalCtrlJack jack = PedalCtrlJack.ctrl1,
  }) {
    link.emit(CtrlMessage(jack: jack, kind: kind, value: value));
    clock.flushMicrotasks();
  }

  void settle() {
    for (var i = 0; i < 20; i++) {
      engine.pump(frames: 0);
      clock
        ..elapse(const Duration(milliseconds: 5))
        ..flushMicrotasks();
    }
  }

  void close() {
    unawaited(cubit.close());
    settle();
    unawaited(controller.dispose());
    unawaited(midi.dispose());
    unawaited(mix.close());
    unawaited(pedal.dispose());
    performance.dispose();
    clock.flushMicrotasks();
  }
}

void main() {
  late _RefusingEngine engine;
  late LooperRepository looper;
  setUp(() async {
    engine = _RefusingEngine();
    looper = LooperRepository(engine: engine);
    expect(
      looper.startEngine(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 2,
          outputChannels: 2,
          maxLoopFrames: 8192,
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    await looper.settleMixSettings();
    expect(
      looper.setTrackEffects(
        channel: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive')],
        chainEnabled: false,
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    await looper.settleFxRecipes();
  });
  tearDown(() async => await looper.dispose());

  void check(
    String name,
    ExternalJackSetup setup,
    void Function(_Rig) body, {
    bool initialOn = false,
    String? initialMidiRaw,
  }) {
    test(name, () {
      fakeAsync((clock) {
        final rig = _Rig(
          clock,
          engine,
          looper,
          setup,
          initialOn: initialOn,
          initialMidiRaw: initialMidiRaw,
        );
        try {
          body(rig);
        } finally {
          rig.close();
        }
      });
    });
  }

  ExternalJackSetup button(
    List<ExternalActivation> activations, {
    List<ExternalParameter> parameters = const [],
  }) => ExternalJackSetup(
    single: ExternalSwitchSetup(
      controls: ExternalControls(
        activations: activations,
        parameters: parameters,
      ),
    ),
  );

  group("a take's own effects and the track's switch together", () {
    const track = FxChainTarget(FxAddress(stage: FxStage.track));
    const lane = FxAddress(stage: FxStage.loop, lane: 0);

    void take(_Rig r) {
      expect(looper.record(), EngineResult.ok);
      engine.pump();
      expect(looper.record(), EngineResult.ok);
      engine.pump();
      expect(
        looper.setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.reverb, slotId: 'reverb'),
          ],
        ),
        EngineResult.ok,
      );
      looper.setTrackChainEnabled(channel: 0, enabled: true);
      r.settle();
      expect(looper.state.tracks.first.lanes.first.hasContent, isTrue);
    }

    void on({required bool expected}) {
      expect(looper.trackChainEnabled(0), expected);
      expect(looper.laneChainEnabled(0, 0), expected);
      expect(
        trackEffectsOn(looper.state.tracks.first, looper.state.fxHeld),
        expected,
      );
    }

    check('by the track footswitch', ExternalJackSetup.empty, (r) {
      take(r);
      r.cubit.toggleTrackChain(0);
      r.settle();
      on(expected: false);
      expect(
        decodeFxChain(r.store.values['lane_effects.0.0'] as String?)
            .chainEnabled,
        isFalse,
      );
      // One of them on is the track's effects on: a press turns all off.
      looper.setLaneChainEnabled(channel: 0, lane: 0, enabled: true);
      r.cubit.toggleTrackChain(0);
      r.settle();
      on(expected: false);
      r.cubit.toggleTrackChain(0);
      r.settle();
      on(expected: true);
    });

    check('by another footswitch put on the track', ExternalJackSetup.empty, (
      r,
    ) {
      take(r);
      unawaited(
        r.cubit.setGlobalBindings(
          PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.clear),
              target: track.canonicalString(),
            ),
          ]),
        ),
      );
      r.cubit.setMode(InteractionMode.fx);
      r.settle();
      r.cubit.activateFootFxPedal(PedalButton.clear);
      r.settle();
      on(expected: false);
      expect(r.cubit.state.fxSwitches[PedalButton.clear]!.lit, isFalse);
      r.cubit.activateFootFxPedal(PedalButton.clear);
      r.settle();
      on(expected: true);
      expect(r.cubit.state.fxSwitches[PedalButton.clear]!.lit, isTrue);
    });

    check(
      'by a CTRL footswitch',
      button([const ExternalActivation(target: track)]),
      (r) {
        take(r);
        for (final expected in [true, false, true]) {
          r
            ..sample(255)
            ..settle()
            ..sample(0)
            ..settle();
          on(expected: expected);
        }
      },
    );

    check(
      'by MIDI, and saved as it was before a hold',
      ExternalJackSetup.empty,
      (r) {
        take(r);
        r.cubit.toggleTrackChain(0);
        r
          ..settle()
          ..bindMidi(target: track.canonicalString())
          ..midiValue(127);
        on(expected: true);
        expect(
          r.fx
              .project(lane, FxChainEnvelope(entries: looper.laneEffects(0, 0)))
              .chainEnabled,
          isFalse,
        );
        r.midiValue(0);
        on(expected: false);
      },
    );

    check(
      'an own chain left empty is not switched off',
      ExternalJackSetup.empty,
      (r) {
        take(r);
        looper.setTrackEffects(channel: 0, effects: const []);
        r.settle();
        r.cubit.toggleTrackChain(0);
        r.settle();
        expect(looper.laneChainEnabled(0, 0), isFalse);
        expect(looper.trackChainEnabled(0), isTrue);
      },
    );
  });

  check(
    'Mixer equal unity reset supersedes actual MIDI Held Released claim',
    ExternalJackSetup.empty,
    (r) {
      r
        ..bindMidi(
          target: const MonitorVolumeTarget(0).canonicalString(),
          low: .2,
        )
        ..midiValue(127);
      expect(looper.monitorVolume(0), 1);
      expect(r.mix.durableSnapshot.monitorLevels[0], .2);
      r.cubit
        ..setMode(InteractionMode.mixer)
        ..selectFootMixerDomain(FootMixerDomain.inputs);
      unawaited(r.cubit.resetFootMixerGain());
      r.settle();
      expect(r.mix.durableSnapshot.monitorLevels[0], 1);
      r.midiValue(0);
      expect(looper.monitorVolume(0), 1);
    },
  );

  check(
    'External New session and MIDI Save session are handed to the session '
    'layer once a press, and not while takes are locked (#1910)',
    const ExternalJackSetup(
      single: ExternalSwitchSetup(
        gestures: ControlGesturePair(
          press: CommandAction(ControlCommand.newLoop),
        ),
      ),
    ),
    (r) {
      r
        ..sample(255)
        ..settle();
      expect((r.newLoops, r.saves), (1, 0));
      r
        ..sample(0)
        ..settle();
      expect((r.newLoops, r.saves), (1, 0));

      r
        ..bindMidi(controls: [MidiActionControl(key: 'session:save')])
        ..midiValue(127);
      expect((r.newLoops, r.saves), (1, 1));
      r.midiValue(0);
      expect((r.newLoops, r.saves), (1, 1));

      r
        ..powerOffUp = true
        ..sample(255)
        ..settle()
        ..midiValue(127);
      expect((r.newLoops, r.saves), (1, 1));
    },
  );

  check(
    'External saved Mixer hold enters once and consumes release',
    const ExternalJackSetup(
      single: ExternalSwitchSetup(
        gestures: ControlGesturePair(hold: ModeAction(InteractionMode.mixer)),
      ),
    ),
    (r) {
      r.sample(255);
      r.clock.elapse(const Duration(milliseconds: 801));
      r.settle();
      expect(r.cubit.state.mode, InteractionMode.mixer);
      r
        ..sample(0)
        ..settle();
      expect(r.cubit.state.mode, InteractionMode.mixer);
    },
  );

  check(
    'MIDI saved Mixer function enters and release does not toggle it',
    ExternalJackSetup.empty,
    (r) {
      r
        ..bindMidi(controls: [MidiActionControl(key: 'mode:mixer')])
        ..midiValue(127);
      expect(r.cubit.state.mode, InteractionMode.mixer);
      r.midiValue(0);
      expect(r.cubit.state.mode, InteractionMode.mixer);
      r.midiValue(127);
      expect(r.cubit.state.mode, InteractionMode.record);
    },
  );

  check(
    'malformed settings survive refused reset and recover on receipt',
    ExternalJackSetup.empty,
    (r) {
      expect(r.cubit.state.midiUnavailable, isTrue);
      r.store.failMidi = true;
      unawaited(r.cubit.resetMidiConfiguration());
      r
        ..clock.flushMicrotasks()
        ..settle();
      expect(r.cubit.state.midiUnavailable, isTrue);
      expect(r.store.values['midi.configuration'], 'broken raw');
      r.store.failMidi = false;
      unawaited(r.cubit.resetMidiConfiguration());
      r
        ..clock.flushMicrotasks()
        ..settle();
      expect(r.cubit.state.midiUnavailable, isFalse);
      expect(r.cubit.state.midiPersistenceUncertain, isFalse);
      expect(r.cubit.state.midiMappings, MidiMappingSet.empty);
    },
    initialMidiRaw: 'broken raw',
  );

  check(
    'unassigned CCs do nothing and mapped contacts dispatch once',
    ExternalJackSetup.empty,
    (r) {
      for (var id = 80; id <= 86; id++) {
        r.midiValue(127, id: id);
      }
      expect(engine.taps, 0);
      r
        ..bindMidi(controls: [MidiActionControl(key: 'command:tap-tempo')])
        ..midiValue(127)
        ..midiValue(127);
      expect(engine.taps, 1);
      r
        ..midiValue(0)
        ..midiValue(127);
      expect(engine.taps, 2);
    },
  );

  check(
    'failed Remote Off remains paused until deliberate confirmed resume',
    ExternalJackSetup.empty,
    (r) {
      r
        ..bindMidi(controls: [MidiActionControl(key: 'command:tap-tempo')])
        ..store.failMidi = true;
      unawaited(r.cubit.setMidiControlEnabled(enabled: false));
      r
        ..clock.flushMicrotasks()
        ..settle();
      expect(r.cubit.state.midiControlEnabled, isTrue);
      expect(r.cubit.state.midiRemotePaused, isTrue);
      expect(r.cubit.state.midiSaveError, isNotNull);
      r.midiValue(127);
      expect(engine.taps, 0);
      r.store.failMidi = false;
      unawaited(r.cubit.setMidiControlEnabled(enabled: true));
      r
        ..clock.flushMicrotasks()
        ..settle();
      expect(r.cubit.state.midiRemotePaused, isFalse);
      expect(engine.taps, 0);
      r.midiValue(127);
      expect(engine.taps, 1);
    },
  );

  check(
    'old editor cannot resume new editor and Learn never dispatches',
    ExternalJackSetup.empty,
    (r) {
      r.bindMidi(controls: [MidiActionControl(key: 'command:tap-tempo')]);
      final first = Object();
      final second = Object();
      r
        ..cubit.beginMidiEdit(device: 'test-midi', owner: first)
        ..cubit.beginMidiEdit(device: 'test-midi', owner: second)
        ..cubit.endMidiEdit(first)
        ..cubit.startMidiLearn(MidiProtocol.standard, owner: second)
        ..midiValue(127);
      expect(engine.taps, 0);
      expect(r.cubit.state.midiEdit!.owner, same(second));
      expect(r.cubit.state.midiEdit!.learn!.reading!.source.number, 21);
      r
        ..cubit.endMidiEdit(second)
        ..midiValue(127);
      expect(engine.taps, 1);
    },
  );

  double physical(MixSettingsSnapshot mix, MixValueTarget target) =>
      switch (target) {
        TrackVolumeTarget(:final channel) => mix.trackLevels[channel] ?? 1,
        LaneVolumeTarget(:final channel, :final lane) =>
          mix.laneLevels[(channel, lane)] ?? 1,
        MonitorVolumeTarget(:final input) => mix.monitorLevels[input] ?? 1,
        TrackPanTarget(:final channel) => mix.trackPans[channel] ?? 0,
        InputPanTarget(:final input) => mix.inputSetup.panOf(input),
        PairBalanceTarget(:final input) => mix.inputSetup.pairs[input] ?? 0,
        OutputLevelTarget(:final bus) => mix.outputSetup.of(bus).level,
        OutputBalanceTarget(:final bus) => mix.outputSetup.of(bus).balance,
        InstrumentLevelTarget() ||
        InstrumentPanTarget() => throw StateError('not a physical control'),
      };

  for (final target in const <MixValueTarget>[
    TrackVolumeTarget(0),
    LaneVolumeTarget(0, 0),
    MonitorVolumeTarget(0),
    TrackPanTarget(0),
    InputPanTarget(0),
    PairBalanceTarget(0),
    OutputLevelTarget(0),
    OutputBalanceTarget(0),
  ]) {
    final gain =
        target is TrackVolumeTarget ||
        target is LaneVolumeTarget ||
        target is MonitorVolumeTarget;
    final low = gain || target is OutputLevelTarget ? 0.0 : -1.0;
    final high = gain && target is! MonitorVolumeTarget ? 2.0 : 1.0;
    // A MIDI mapping on a level fader tops at unity (decision 46); an
    // External switch value keeps its authored +6 dB.
    final midiHigh = target is TrackVolumeTarget || target is LaneVolumeTarget
        ? 1.0
        : high;
    check(
      'MIDI and External ${target.canonicalString()} '
      'share full range and durable low',
      button(
        [],
        parameters: [
          ExternalParameter(
            target: target,
            active: 1,
            inactive: 0,
            condition: ExternalValueCondition.heldReleased,
          ),
        ],
      ),
      (r) {
        if (target is PairBalanceTarget) {
          unawaited(r.mix.setInputPair(input: 0, paired: true));
          r.settle();
          expect(looper.inputSetup.pairs, contains(0));
        }
        r
          ..sample(255)
          ..settle();
        expect(
          physical(looper.mixSettingsSnapshot, target),
          closeTo(high, 1e-6),
        );
        expect(physical(r.mix.durableSnapshot, target), closeTo(low, 1e-6));
        r
          ..sample(0)
          ..settle();
        expect(
          physical(looper.mixSettingsSnapshot, target),
          closeTo(low, 1e-6),
        );
        r
          ..bindMidi(target: target.canonicalString(), low: low, high: high)
          ..midiValue(127);
        expect(
          physical(looper.mixSettingsSnapshot, target),
          closeTo(midiHigh, 1e-6),
        );
        expect(physical(r.mix.durableSnapshot, target), closeTo(low, 1e-6));
        r.midiValue(0);
        expect(
          physical(looper.mixSettingsSnapshot, target),
          closeTo(low, 1e-6),
        );
      },
    );
  }

  for (final midi in [false, true]) {
    for (final later in [false, true]) {
      check(
        '${midi ? 'MIDI' : 'External'} authored release respects '
        '${later ? 'newer' : 'superseded'} ordinary mix intent',
        button(
          [],
          parameters: [
            ExternalParameter(
              target: const TrackPanTarget(0),
              active: .9,
              inactive: .2,
              condition: ExternalValueCondition.heldReleased,
            ),
          ],
        ),
        (r) {
          unawaited(r.mix.setTrackPan(.25));
          r.settle();
          if (midi) {
            r
              ..bindMidi(
                target: const TrackPanTarget(0).canonicalString(),
                low: -.6,
                high: .8,
              )
              ..midiValue(127);
          } else {
            r
              ..sample(255)
              ..settle();
          }
          expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(.8, 1e-6));
          if (later) {
            unawaited(r.mix.setTrackPan(.3));
            r.settle();
          }
          if (midi) {
            r.midiValue(0);
          } else {
            r
              ..sample(0)
              ..settle();
          }
          expect(
            looper.mixSettingsSnapshot.trackPans[0],
            closeTo(later ? .3 : -.6, 1e-6),
          );
        },
      );
    }
    // A refused Held voids its whole gesture, so its Released does nothing
    // (#1153), whether or not an ordinary edit came first.
    for (final edited in [false, true]) {
      check(
        '${midi ? 'MIDI' : 'External'} refused press voids its Released'
        '${edited ? ' and preserves ordinary mix intent' : ''}',
        button(
          [],
          parameters: [
            ExternalParameter(
              target: const TrackPanTarget(0),
              active: .9,
              inactive: .2,
              condition: ExternalValueCondition.heldReleased,
            ),
          ],
        ),
        (r) {
          if (edited) {
            unawaited(r.mix.setTrackPan(.25));
            r.settle();
          }
          final before = looper.mixSettingsSnapshot.trackPans[0] ?? 0;
          r.store.failMix = true;
          if (midi) {
            r
              ..bindMidi(
                target: const TrackPanTarget(0).canonicalString(),
                low: -.6,
                high: .8,
              )
              ..midiValue(127);
          } else {
            r
              ..sample(255)
              ..settle();
          }
          expect(looper.mixSettingsSnapshot.trackPans[0] ?? 0, before);
          r.store.failMix = false;
          if (midi) {
            r.midiValue(0);
          } else {
            r
              ..sample(0)
              ..settle();
          }
          expect(looper.mixSettingsSnapshot.trackPans[0] ?? 0, before);
        },
      );
    }
  }

  check(
    'a Held that lands while its switch retires still owes its Released',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: const TrackPanTarget(0),
          active: .9,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      // An older ordinary pan never outranks the authored Released.
      unawaited(r.mix.setTrackPan(.25));
      r.settle();
      final gate = r.store.mixGate = Completer<void>();
      r.sample(255);
      // The jack goes away while the Held's Mixer write is in flight.
      r.link.emit(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.none,
          value: 0,
        ),
      );
      r.clock.flushMicrotasks();
      r.store.mixGate = null;
      gate.complete();
      r.settle();
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(-.6, 1e-6));
    },
  );

  check(
    "retiring a latch's Mixer value leaves no holder behind a MIDI hold",
    ExternalJackSetup(
      single: ExternalSwitchSetup(
        hardware: ExternalSwitchHardware.latching,
        controls: ExternalControls(
          parameters: [
            ExternalParameter(
              target: const TrackPanTarget(0),
              active: .5,
              inactive: .2,
            ),
          ],
        ),
      ),
    ),
    (r) {
      r
        ..bindMidi(
          target: const TrackPanTarget(0).canonicalString(),
          low: -.6,
          high: .8,
        )
        ..sample(0)
        ..settle()
        ..sample(255)
        ..settle();
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(0, 1e-6));
      r.midiValue(127);
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(.8, 1e-6));
      r.link.emit(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.none,
          value: 0,
        ),
      );
      r
        ..settle()
        ..midiValue(0);
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(-.6, 1e-6));
    },
  );

  check(
    'missing External mix sibling does not reject a valid held target',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: const TrackPanTarget(0),
          active: .9,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
        ExternalParameter(
          target: const PairBalanceTarget(0),
          active: 1,
          inactive: 0,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      expect(looper.inputSetup.pairs, isEmpty);
      r
        ..sample(255)
        ..settle();
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(.8, 1e-6));
      expect(r.mix.durableSnapshot.trackPans[0], closeTo(-.6, 1e-6));
      r
        ..sample(0)
        ..settle();
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(-.6, 1e-6));
      expect(looper.inputSetup.pairs, isEmpty);
    },
  );

  check(
    'pair replacement detaches MIDI and External held releases',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: const PairBalanceTarget(0),
          active: .875,
          inactive: .375,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      void pair({required bool linked}) {
        unawaited(r.mix.setInputPair(input: 0, paired: linked));
        r.settle();
      }

      pair(linked: true);
      r
        ..bindMidi(
          target: const PairBalanceTarget(0).canonicalString(),
          low: -.25,
          high: .75,
        )
        ..midiValue(127);
      expect(looper.inputSetup.pairs[0], .75);
      pair(linked: false);
      pair(linked: true);
      r.midiValue(0);
      expect(looper.inputSetup.pairs[0], 0);
      expect(r.mix.durableSnapshot.inputSetup.pairs[0], 0);
      r
        ..sample(255)
        ..settle();
      expect(looper.inputSetup.pairs[0], .75);
      pair(linked: false);
      pair(linked: true);
      r
        ..sample(0)
        ..settle();
      expect(looper.inputSetup.pairs[0], 0);
      expect(r.mix.durableSnapshot.inputSetup.pairs[0], 0);
    },
  );

  check(
    'External retirement restores surviving MIDI live and durable endpoints',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: const TrackVolumeTarget(0),
          active: const TrackVolumeTarget(0).fromDomain(.6),
          inactive: const TrackVolumeTarget(0).fromDomain(.3),
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      r
        ..bindMidi(
          target: const TrackVolumeTarget(0).canonicalString(),
          low: .2,
          high: .8,
        )
        ..midiValue(127);
      expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.2, 1e-12));
      r
        ..sample(255)
        ..settle();
      expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.3, 1e-12));
      r
        ..link.emit(
          const CtrlMessage(
            jack: PedalCtrlJack.ctrl1,
            kind: PedalCtrlKind.none,
            value: 0,
          ),
        )
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.8, .0001));
      expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.2, .0001));
    },
  );

  check(
    'accepted reset and hardware encoder survive older MIDI release',
    ExternalJackSetup.empty,
    (r) {
      r
        ..bindMidi(
          target: const TrackVolumeTarget(0).canonicalString(),
          low: .2,
          high: .8,
        )
        ..midiValue(127);
      unawaited(r.mix.resetMixer());
      r
        ..clock.flushMicrotasks()
        ..settle()
        ..midiValue(0);
      expect(looper.mixSettingsSnapshot.trackLevels[0] ?? 1, 1);
      r
        ..bindMidi(
          id: 22,
          target: const MasterGainTarget().canonicalString(),
          low: .2,
          high: .8,
        )
        ..midiValue(127, id: 22)
        ..cubit.encoderTurned(1);
      final hardware = looper.masterGain;
      r.midiValue(0, id: 22);
      expect(looper.masterGain, hardware);
    },
  );

  check(
    'built-in toggle and equal Track FX on supersede older MIDI power hold',
    const ExternalJackSetup(
      single: ExternalSwitchSetup(
        gestures: ControlGesturePair(
          press: CommandAction(ControlCommand.trackFxOn),
        ),
      ),
    ),
    (r) {
      r
        ..bindMidi()
        ..midiValue(127)
        ..cubit.toggleTrackChain(0)
        ..settle()
        ..cubit.toggleTrackChain(0)
        ..settle()
        ..midiValue(0);
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..midiValue(127)
        // An equal-value write from the Track FX on command (the former
        // FX-mode Stop hold) still takes ownership from the MIDI hold.
        ..sample(255)
        ..settle()
        ..sample(0)
        ..settle()
        ..midiValue(0);
      expect(looper.trackChainEnabled(0), isTrue);
    },
  );

  for (final behavior in [MidiBehavior.continuous, MidiBehavior.toggle]) {
    check(
      '$behavior retirement preserves accepted sound over older UI value',
      ExternalJackSetup.empty,
      (r) {
        unawaited(r.mix.setTrackVolume(.3));
        r
          ..clock.flushMicrotasks()
          ..settle()
          ..bindMidi(
            target: const TrackVolumeTarget(0).canonicalString(),
            high: .8,
            protocol: behavior == MidiBehavior.continuous
                ? MidiProtocol.relative
                : MidiProtocol.standard,
            behavior: behavior,
          )
          ..midiValue(behavior == MidiBehavior.continuous ? 50 : 127);
        final accepted = looper.mixSettingsSnapshot.trackLevels[0]!;
        expect(accepted, greaterThan(.3));
        unawaited(r.cubit.setMidiControlEnabled(enabled: false));
        r
          ..clock.flushMicrotasks()
          ..settle();
        expect(looper.mixSettingsSnapshot.trackLevels[0], accepted);
        expect(r.mix.durableSnapshot.trackLevels[0], accepted);
      },
    );
  }

  for (final behavior in [MidiBehavior.continuous, MidiBehavior.toggle]) {
    check(
      '$behavior non-held intent replaces older External durable projection',
      button(
        [],
        parameters: [
          ExternalParameter(
            target: const TrackVolumeTarget(0),
            active: const TrackVolumeTarget(0).fromDomain(.75),
            inactive: const TrackVolumeTarget(0).fromDomain(.4),
            condition: ExternalValueCondition.heldReleased,
          ),
        ],
      ),
      (r) {
        unawaited(r.mix.setTrackVolume(.47));
        r
          ..clock.flushMicrotasks()
          ..settle()
          ..bindMidi(
            target: const TrackVolumeTarget(0).canonicalString(),
            high: 1.5,
            protocol: behavior == MidiBehavior.continuous
                ? MidiProtocol.relative
                : MidiProtocol.standard,
            behavior: behavior,
          )
          ..sample(255)
          ..settle();
        expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.75, 1e-6));
        expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.4, 1e-6));

        r.midiValue(behavior == MidiBehavior.continuous ? 50 : 127);
        const accepted = 1.5;
        expect(
          looper.mixSettingsSnapshot.trackLevels[0],
          closeTo(accepted, 1e-6),
        );
        expect(r.mix.durableSnapshot.trackLevels[0], closeTo(accepted, 1e-6));
        unawaited(r.cubit.setMidiControlEnabled(enabled: false));
        r
          ..clock.flushMicrotasks()
          ..settle();
        expect(
          looper.mixSettingsSnapshot.trackLevels[0],
          closeTo(accepted, 1e-6),
        );
        expect(r.mix.durableSnapshot.trackLevels[0], closeTo(accepted, 1e-6));
        r
          ..sample(0)
          ..settle();
        expect(
          looper.mixSettingsSnapshot.trackLevels[0],
          closeTo(accepted, 1e-6),
        );
        expect(r.mix.durableSnapshot.trackLevels[0], closeTo(accepted, 1e-6));

        r
          ..sample(255)
          ..settle();
        expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.75, 1e-6));
        expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.4, 1e-6));
        r
          ..sample(0)
          ..settle();
        expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.4, 1e-6));
        expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.4, 1e-6));
      },
    );
  }

  check(
    'refused non-held intent preserves older External durable projection',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: const TrackVolumeTarget(0),
          active: const TrackVolumeTarget(0).fromDomain(.75),
          inactive: const TrackVolumeTarget(0).fromDomain(.4),
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      r
        ..bindMidi(
          target: const TrackVolumeTarget(0).canonicalString(),
          high: 1.5,
          behavior: MidiBehavior.toggle,
        )
        ..sample(255)
        ..settle();
      r.store.failMixWrites = 1;
      r.midiValue(127);
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.75, 1e-6));
      expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.4, 1e-6));
      unawaited(r.cubit.setMidiControlEnabled(enabled: false));
      r
        ..clock.flushMicrotasks()
        ..settle()
        ..sample(0)
        ..settle();
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.4, 1e-6));
      expect(r.mix.durableSnapshot.trackLevels[0], closeTo(.4, 1e-6));
    },
  );

  for (final gap in [99, 101]) {
    check(
      'CC14 uses ${gap}ms native capture interval while dispatch is blocked',
      ExternalJackSetup.empty,
      (r) {
        r
          ..bindMidi()
          ..bindMidi(
            id: 1,
            target: const MasterGainTarget().canonicalString(),
            protocol: MidiProtocol.cc14,
            behavior: MidiBehavior.continuous,
          )
          ..store.fxGate = Completer<void>()
          ..midiValue(127);
        void cc(int id, int value, int micros) {
          r
            ..midi.push(
              RawControllerInput(
                kind: ControllerSourceKind.midiCc,
                id: id,
                value: value,
              ),
              timestampMicros: micros,
            )
            ..clock.flushMicrotasks();
        }

        cc(1, 127, 1000000);
        cc(33, 127, 1000000 + gap * 1000);
        cc(1, 0, 2000000);
        cc(33, 0, 2000001);
        r
          ..clock.elapse(const Duration(milliseconds: 500))
          ..store.fxGate!.complete()
          ..clock.flushMicrotasks()
          ..settle();
        expect(looper.masterGain, gap == 99 ? 0 : 1);
      },
    );
  }

  check(
    'built-in captured-prior restore becomes fresh shared intent',
    ExternalJackSetup.empty,
    (r) {
      unawaited(
        r.cubit.setGlobalBindings(
          PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track1, bank: 0),
              target: _chain.canonicalString(),
              behavior: BindingBehavior.momentary,
            ),
          ]),
        ),
      );
      r
        ..clock.flushMicrotasks()
        ..cubit.setMode(InteractionMode.fx)
        ..link.press(PedalButton.track1, down: true)
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..bindMidi()
        ..midiValue(127)
        ..link.press(PedalButton.track1, down: false)
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r.midiValue(0);
      expect(looper.trackChainEnabled(0), isFalse);
    },
  );

  check(
    'delayed monitor metadata save cannot resurrect a released MIDI snapshot',
    ExternalJackSetup.empty,
    (r) {
      const address = FxAddress(stage: FxStage.input);
      const target = FxParamTarget(
        address: address,
        slotId: 'monitor-drive',
        param: 0,
      );
      expect(
        looper.setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive, slotId: 'monitor-drive'),
          ],
        ),
        EngineResult.ok,
      );
      r.settle();
      final monitor = MonitorCubit(
        repository: looper,
        settings: r.settings,
        mixSettings: r.mix,
        fxPersistence: r.fx,
      );
      r
        ..bindMidi(target: target.canonicalString(), low: .2, high: .8)
        ..midiValue(127)
        ..store.monitorModeGate = Completer<void>();
      var saved = false;
      monitor.projectFromRepository();
      unawaited(
        r.fx
            .saveConfirmed(const FxAddress(stage: FxStage.input), r.settings)
            .then((_) => saved = true),
      );
      r
        ..clock.flushMicrotasks()
        ..settle();
      expect(saved, isFalse);
      r
        ..midiValue(0)
        ..store.monitorModeGate!.complete()
        ..clock.flushMicrotasks()
        ..settle();
      expect(saved, isTrue);
      final envelope = decodeFxChain(r.store.values['monitor_fx.0'] as String?);
      expect(
        (envelope.entries.single as BuiltInEffect).params.first,
        closeTo(.2, .0001),
      );
      unawaited(monitor.close());
      r.clock.flushMicrotasks();
    },
  );

  check(
    'shutdown waits for track and monitor toggle storage',
    ExternalJackSetup.empty,
    (r) {
      r
        ..store.fxGate = Completer<void>()
        ..cubit.toggleTrackChain(0)
        ..settle();
      var done = false;
      unawaited(r.cubit.flushMidiConfiguration().then((_) => done = true));
      r.clock.flushMicrotasks();
      expect(done, isFalse);
      r
        ..store.fxGate!.complete()
        ..clock.flushMicrotasks()
        ..settle();
      expect(done, isTrue);
      expect(
        looper.setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive, slotId: 'monitor-drive'),
          ],
        ),
        EngineResult.ok,
      );
      r.settle();
      final fx = FxCubit(
        repository: looper,
        edits: FxEdits(looper: looper, settings: r.settings, persistence: r.fx),
      );
      r
        ..clock.flushMicrotasks()
        ..settle()
        ..store.monitorFxGate = Completer<void>();
      expect(
        fx
            .setEffectEnabled(
              const FxAddress(stage: FxStage.input),
              'monitor-drive',
              enabled: false,
            )
            .status,
        FxEditStatus.applied,
      );
      r.settle();
      done = false;
      unawaited(r.fx.flush().then((_) => done = true));
      r.clock.flushMicrotasks();
      expect(done, isFalse);
      r
        ..store.monitorFxGate!.complete()
        ..clock.flushMicrotasks()
        ..settle();
      expect(done, isTrue);
      unawaited(fx.close());
      r.clock.flushMicrotasks();
    },
  );

  check(
    'one owner applies all power and parameter rows together',
    button(
      [
        const ExternalActivation(
          target: _chain,
          condition: ExternalCondition.held,
        ),
        const ExternalActivation(
          target: _slot,
          condition: ExternalCondition.held,
        ),
      ],
      parameters: [
        ExternalParameter(
          target: _param,
          active: .8,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      r
        ..sample(255)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      expect(looper.trackEffects(0).single.enabled, isTrue);
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.8, .0001),
      );
      r
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      expect(looper.trackEffects(0).single.enabled, isFalse);
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.2, .0001),
      );
    },
  );
  check(
    'Released is literal, source loss never synthesizes its true endpoint',
    button([
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.released,
      ),
    ]),
    (r) {
      r
        ..sample(255)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..sample(255)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r
        ..sample(0, kind: PedalCtrlKind.none)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
    },
  );
  const right = FxAddress(stage: FxStage.input, index: 1);
  const rightSlot = FxSlotTarget(address: right, slotId: 'own');
  const rightParam = FxParamTarget(address: right, slotId: 'own', param: 0);
  BuiltInEffect own() => looper.monitorEffects(1).single as BuiltInEffect;
  void ownEffect(_Rig r) {
    looper.setMonitorEffects(
      input: 1,
      effects: [
        BuiltInEffect(
          type: TrackEffectType.drive,
          slotId: 'own',
          enabled: false,
        ),
      ],
    );
    r.settle();
  }

  void pair(_Rig r, {required bool paired}) {
    expect(looper.setInputPair(input: 0, paired: paired), EngineResult.ok);
    r.settle();
    expect(looper.inputChainRests(1), paired);
  }

  check(
    'an external switch leaves the resting effects of a linked right input '
    'alone, and takes them again once unlinked (SEG-256)',
    button(
      [
        const ExternalActivation(
          target: rightSlot,
          condition: ExternalCondition.held,
        ),
      ],
      parameters: [
        ExternalParameter(
          target: rightParam,
          active: .8,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      ownEffect(r);
      pair(r, paired: true);
      final before = own();
      r
        ..sample(255)
        ..settle();
      expect(own(), before);
      r
        ..sample(0)
        ..settle();
      expect(own(), before);
      pair(r, paired: false);
      r
        ..sample(255)
        ..settle();
      expect(own().enabled, isTrue);
      expect(own().params[0], closeTo(.8, .0001));
      // Linked under a held switch: what it held still ends.
      pair(r, paired: true);
      r
        ..sample(0)
        ..settle();
      expect(own().enabled, isFalse);
      expect(own().params[0], closeTo(.2, .0001));
    },
  );
  check(
    'a MIDI control leaves the resting effects of a linked right input alone, '
    'and takes them again once unlinked (SEG-256)',
    ExternalJackSetup.empty,
    (r) {
      ownEffect(r);
      r
        ..bindMidi(target: rightSlot.canonicalString())
        ..bindMidi(id: 22, target: rightParam.canonicalString(), high: .9);
      pair(r, paired: true);
      final before = own();
      r
        ..midiValue(127)
        ..midiValue(127, id: 22);
      expect(own(), before);
      r
        ..midiValue(0)
        ..midiValue(0, id: 22);
      expect(own(), before);
      pair(r, paired: false);
      r
        ..midiValue(127)
        ..midiValue(127, id: 22);
      expect(own().enabled, isTrue);
      expect(own().params[0], closeTo(.9, .0001));
      pair(r, paired: true);
      r.midiValue(0);
      expect(own().enabled, isFalse);
    },
  );
  check(
    'release before recipe acknowledgment cannot strand a held activation',
    button([
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.held,
      ),
    ]),
    (r) {
      r
        ..sample(255)
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
    },
  );
  check(
    "an expression pedal sweeps a Reverb over the rack's 15 ER rooms",
    ExternalJackSetup(
      type: ExternalJackType.expression,
      expression: ExternalExpressionSetup(
        calibration: ExpressionCalibration(heel: 0, toe: 255),
        mappings: [ExpressionMapping(target: _room)],
      ),
    ),
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_reverb()]),
        EngineResult.ok,
      );
      r
        ..settle()
        ..sample(0, kind: PedalCtrlKind.expression)
        ..sample(255, kind: PedalCtrlKind.expression)
        ..settle();
      expect(_roomPosition(looper), closeTo(18, 1e-3));
      r
        ..sample(0, kind: PedalCtrlKind.expression)
        ..settle();
      expect(_roomPosition(looper), closeTo(4, 1e-3));
    },
  );
  check(
    "a MIDI value lands a Reverb on one of the rack's 15 ER rooms",
    ExternalJackSetup.empty,
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_reverb()]),
        EngineResult.ok,
      );
      r
        ..settle()
        ..bindMidi(
          target: _room.canonicalString(),
          behavior: MidiBehavior.continuous,
        )
        // The knob picks up at the room's own setting, 5 of the 14 steps.
        ..midiValue(45);
      expect(_roomPosition(looper), closeTo(9, 1e-3));
      r.midiValue(64); // 64 / 127 x 14 = 7.1: the eighth room
      expect(_roomPosition(looper), closeTo(11, 1e-3));
      r.midiValue(127);
      expect(_roomPosition(looper), closeTo(18, 1e-3));
    },
  );
  for (final midi in [false, true]) {
    final by = midi ? 'MIDI' : 'External';
    ExternalJackSetup held(FxParamTarget target) => midi
        ? ExternalJackSetup.empty
        : button(
            [],
            parameters: [
              ExternalParameter(
                target: target,
                active: 1,
                inactive: 0,
                condition: ExternalValueCondition.heldReleased,
              ),
            ],
          );
    void start(_Rig r, FxParamTarget target) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_dubEq()]),
        EngineResult.ok,
      );
      r.settle();
      if (midi) r.bindMidi(target: target.canonicalString());
    }

    void press(_Rig r, {required bool down}) {
      if (midi) {
        r.midiValue(down ? 127 : 0);
      } else {
        r
          ..sample(down ? 255 : 0)
          ..settle();
      }
    }

    check(
      "$by letting go of the Dub EQ's Mid Freq gives its gain back",
      held(_midFreq),
      (r) {
        start(r, _midFreq);
        expect(
          looper.setTrackEffectParam(
            channel: 0,
            index: 0,
            param: _midGain.param,
            value: .3,
          ),
          EngineResult.ok,
        );
        r.fx.ordinaryParameterAt(_midGain.address, 0, _midGain.param, .3);
        r.settle();
        press(r, down: true);
        expect(_eqRow(looper, _midFreq), closeTo(1, 1e-6));
        expect(_eqRow(looper, _midGain), closeTo(1, 1e-6));
        press(r, down: false);
        expect(_eqRow(looper, _midFreq), closeTo(0, 1e-6));
        expect(_eqRow(looper, _midGain), closeTo(.3, 1e-6));
      },
    );
    check(
      "$by letting go of the Dub EQ's gain keeps what Mid Freq set since",
      held(_midGain),
      (r) {
        start(r, _midGain);
        r.bindMidi(
          id: 22,
          target: _midFreq.canonicalString(),
          behavior: MidiBehavior.continuous,
        );
        press(r, down: true);
        expect(_eqRow(looper, _midGain), closeTo(1, 1e-6));
        // The knob passes where Mid Freq stands, so it picks it up.
        for (final value in [0, 127, 64]) {
          r.midiValue(value, id: 22);
        }
        final set = _eqRow(looper, _midFreq);
        expect(set, closeTo(64 / 127, 1e-6));
        expect(_eqRow(looper, _midGain), closeTo(set, 1e-6));
        press(r, down: false);
        expect(_eqRow(looper, _midFreq), closeTo(set, 1e-6));
        expect(_eqRow(looper, _midGain), closeTo(set, 1e-6));
      },
    );
  }
  check(
    'one MIDI mapping on both Dub EQ rows releases each to its own low',
    ExternalJackSetup.empty,
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_dubEq()]),
        EngineResult.ok,
      );
      r
        ..settle()
        ..bindMidi(
          controls: [
            MidiParameterControl(
              key: _midFreq.canonicalString(),
              low: .1,
              high: .9,
            ),
            MidiParameterControl(
              key: _midGain.canonicalString(),
              low: .2,
              high: .8,
            ),
          ],
        )
        ..midiValue(127);
      expect(_eqRow(looper, _midFreq), closeTo(.9, 1e-6));
      expect(_eqRow(looper, _midGain), closeTo(.8, 1e-6));
      r.midiValue(0);
      expect(_eqRow(looper, _midFreq), closeTo(.1, 1e-6));
      expect(_eqRow(looper, _midGain), closeTo(.2, 1e-6));
    },
  );
  check(
    "a gain set while MIDI holds the Dub EQ's Mid Freq is the one saved",
    ExternalJackSetup.empty,
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_dubEq()]),
        EngineResult.ok,
      );
      r
        ..settle()
        ..bindMidi(target: _midFreq.canonicalString())
        ..midiValue(127);
      expect(
        looper.setTrackEffectParam(
          channel: 0,
          index: 0,
          param: _midGain.param,
          value: .6,
        ),
        EngineResult.ok,
      );
      r.fx.ordinaryParameterAt(_midGain.address, 0, _midGain.param, .6);
      r.settle();
      final saved =
          r.fx
                  .project(
                    _midGain.address,
                    FxChainEnvelope(entries: looper.trackEffects(0)),
                  )
                  .entries
                  .single
              as BuiltInEffect;
      expect(saved.params[_midFreq.param], closeTo(0, 1e-6));
      expect(saved.params[_midGain.param], closeTo(.6, 1e-6));
    },
  );
  check(
    "calibrating a pedal latched on the Dub EQ's Mid Freq moves nothing",
    button(
      [],
      parameters: [ExternalParameter(target: _midFreq, active: 1, inactive: 0)],
    ),
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_dubEq()]),
        EngineResult.ok,
      );
      r.settle();
      expect(
        looper.setTrackEffectParam(
          channel: 0,
          index: 0,
          param: _midGain.param,
          value: .3,
        ),
        EngineResult.ok,
      );
      r.fx.ordinaryParameterAt(_midGain.address, 0, _midGain.param, .3);
      r
        ..settle()
        ..sample(255)
        ..sample(0)
        ..settle();
      expect(_eqRow(looper, _midGain), closeTo(1, 1e-6));
      r
        ..cubit.beginExternalCalibration(PedalCtrlJack.ctrl1, owner: Object())
        ..settle();
      expect(_eqRow(looper, _midFreq), closeTo(1, 1e-6));
      expect(_eqRow(looper, _midGain), closeTo(1, 1e-6));
    },
  );
  check(
    "an expression pedal moves a Harmonizer's interval its mode hides",
    ExternalJackSetup(
      type: ExternalJackType.expression,
      expression: ExternalExpressionSetup(
        calibration: ExpressionCalibration(heel: 0, toe: 255),
        mappings: [ExpressionMapping(target: _interval)],
      ),
    ),
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_harmonizer()]),
        EngineResult.ok,
      );
      expect(
        fxEditorControls(_harmonizer()).params,
        isNot(contains(_interval.param)),
      );
      r
        ..settle()
        ..sample(0, kind: PedalCtrlKind.expression)
        ..sample(255, kind: PedalCtrlKind.expression)
        ..settle();
      expect(_intervalPosition(looper), closeTo(13, 1e-3));
      r
        ..sample(0, kind: PedalCtrlKind.expression)
        ..settle();
      expect(_intervalPosition(looper), closeTo(0, 1e-3));
    },
  );
  check(
    "a MIDI value moves a Harmonizer's interval its mode hides",
    ExternalJackSetup.empty,
    (r) {
      expect(
        looper.setTrackEffects(channel: 0, effects: [_harmonizer()]),
        EngineResult.ok,
      );
      r
        ..settle()
        ..bindMidi(
          target: _interval.canonicalString(),
          behavior: MidiBehavior.continuous,
        )
        ..midiValue(0)
        ..midiValue(127);
      expect(_intervalPosition(looper), closeTo(13, 1e-3));
      r.midiValue(0);
      expect(_intervalPosition(looper), closeTo(0, 1e-3));
    },
  );
  check(
    'reversed byte precision with calibration replay suppression',
    ExternalJackSetup(
      type: ExternalJackType.expression,
      expression: ExternalExpressionSetup(
        calibration: ExpressionCalibration(heel: 255, toe: 0),
        mappings: [ExpressionMapping(target: _param)],
      ),
    ),
    (r) {
      r
        ..sample(255, kind: PedalCtrlKind.expression)
        ..sample(201, kind: PedalCtrlKind.expression)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(54 / 255, .0001),
      );
      final calibration = Object();
      r
        ..cubit.beginExternalCalibration(
          PedalCtrlJack.ctrl1,
          owner: calibration,
        )
        ..sample(0, kind: PedalCtrlKind.expression)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(54 / 255, .0001),
      );
      r
        ..cubit.endExternalCalibration(calibration)
        ..sample(0, kind: PedalCtrlKind.expression)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(54 / 255, .0001),
      );
      r
        ..sample(1, kind: PedalCtrlKind.expression)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(254 / 255, .0001),
      );
    },
  );
  check(
    'false held priority and available Released survive MIDI retirement',
    button([
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.released,
      ),
    ]),
    (r) {
      r.bindMidi();
      void midi(int value) {
        r
          ..midi.push(
            RawControllerInput(
              kind: ControllerSourceKind.midiCc,
              id: 21,
              value: value,
            ),
          )
          ..clock.flushMicrotasks();
      }

      midi(127);
      r.settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..sample(255)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      midi(0);
      r.settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..sample(255)
        ..settle();
      midi(127);
      r.settle();
      expect(looper.trackChainEnabled(0), isTrue);
      midi(0);
      r.settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
    },
  );
  check(
    'old calibration owner cannot release a newer editor',
    ExternalJackSetup(
      type: ExternalJackType.expression,
      expression: ExternalExpressionSetup(
        calibration: ExpressionCalibration(heel: 0, toe: 255),
        mappings: [ExpressionMapping(target: _param)],
      ),
    ),
    (r) {
      final old = Object();
      r.cubit.beginExternalCalibration(PedalCtrlJack.ctrl1, owner: old);
      final next = Object();
      r
        ..cubit.beginExternalCalibration(PedalCtrlJack.ctrl1, owner: next)
        ..cubit.endExternalCalibration(old)
        ..sample(0, kind: PedalCtrlKind.expression)
        ..sample(255, kind: PedalCtrlKind.expression)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        isNot(1),
      );
      r
        ..cubit.endExternalCalibration(next)
        ..sample(0, kind: PedalCtrlKind.expression)
        ..sample(254, kind: PedalCtrlKind.expression)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(254 / 255, .0001),
      );
    },
  );
  check(
    'incompatible HELLO retires held state and never accepts queued old input',
    button([
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.held,
      ),
    ]),
    (r) {
      r
        ..sample(255)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..link.emit(
          const HelloMessage(
            protocolVersion: PedalLinkCodec.protocolVersion + 1,
            firmwareMajor: 1,
            firmwareMinor: 0,
          ),
        )
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r
        ..link.hello()
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r
        ..sample(255)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
    },
  );
  check(
    'saved source intent survives downstream changes and queued toggles',
    button([const ExternalActivation(target: _chain)]),
    (r) {
      const input = PedalCtrlInput(PedalCtrlJack.ctrl1, PedalCtrlContact.tip);
      expect(r.cubit.state.pedalSetup.external.logicalOn[input], isTrue);
      r
        ..sample(255)
        ..sample(0)
        ..settle();
      expect(r.cubit.state.pedalSetup.external.logicalOn[input], isFalse);
      r
        ..sample(255)
        ..sample(0)
        ..sample(255)
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      expect(
        PedalSetup.decode(r.store.values['pedal.setup']! as String)
            .external
            .logicalOn[input],
        isFalse,
      );
    },
    initialOn: true,
  );
  check(
    'failed persistence keeps live direction and permits same-value retry',
    button([const ExternalActivation(target: _chain)]),
    (r) {
      const input = PedalCtrlInput(PedalCtrlJack.ctrl1, PedalCtrlContact.tip);
      r
        ..store.failSetup = true
        ..sample(255)
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      expect(r.cubit.state.pedalSetupRuntimeUnsaved, isTrue);
      expect(r.cubit.state.pedalSetup.external.logicalOn[input], isFalse);
      r
        ..sample(255)
        ..sample(0)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
      r.store.failSetup = false;
      unawaited(r.cubit.setPedalSetup(r.cubit.state.pedalSetup));
      r.clock.flushMicrotasks();
      expect(r.cubit.state.pedalSetupRuntimeUnsaved, isFalse);
      expect(
        PedalSetup.decode(r.store.values['pedal.setup']! as String)
            .external
            .logicalOn[input],
        isFalse,
      );
    },
  );
  check(
    'numeric disconnect reapplies surviving endpoint then literal Released',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: _param,
          active: .8,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      unawaited(
        r.cubit.setPedalSetup(
          r.cubit.state.pedalSetup.copyWith(
            external: r.cubit.state.pedalSetup.external.withJack(
              PedalCtrlJack.ctrl2,
              button(
                [],
                parameters: [
                  ExternalParameter(
                    target: _param,
                    active: .6,
                    inactive: .3,
                    condition: ExternalValueCondition.heldReleased,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      r
        ..clock.flushMicrotasks()
        ..sample(255)
        ..settle()
        ..sample(255, jack: PedalCtrlJack.ctrl2)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.6, .0001),
      );
      r
        ..sample(0, jack: PedalCtrlJack.ctrl2, kind: PedalCtrlKind.none)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.8, .0001),
      );
      r
        ..sample(0, kind: PedalCtrlKind.none)
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.2, .0001),
      );
    },
  );
  check(
    'refused numeric disconnect is retained until mix admission becomes safe',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: _param,
          active: .8,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      r
        ..sample(255)
        ..settle();
      engine.refuseRecipes = true;
      r
        ..sample(0, kind: PedalCtrlKind.none)
        ..clock.flushMicrotasks();
      expect(engine.refused, 2);
      r.clock.elapse(const Duration(milliseconds: 100));
      expect(
        engine.refused,
        2,
        reason: 'no retry loop while eligibility is unchanged',
      );
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.8, .0001),
      );
      engine.refuseRecipes = false;
      expect(
        looper.applyMixSettings(
          looper.mixSettingsSnapshot.copyWith(trackLevels: {0: .5}),
        ),
        EngineResult.ok,
      );
      r.settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.2, .0001),
      );
    },
  );
  check(
    'release retry resolves a MIDI holder acquired during recipe wait',
    button([
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.held,
      ),
    ]),
    (r) {
      r
        ..bindMidi()
        ..sample(255)
        ..settle();
      expect(
        looper.setTrackEffects(
          channel: 0,
          effects: looper.trackEffects(0),
          chainEnabled: true,
        ),
        EngineResult.ok,
      );
      r
        ..sample(0)
        ..midi.push(
          const RawControllerInput(
            kind: ControllerSourceKind.midiCc,
            id: 21,
            value: 127,
          ),
        )
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..midi.push(
          const RawControllerInput(
            kind: ControllerSourceKind.midiCc,
            id: 21,
            value: 0,
          ),
        )
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
    },
  );
  check(
    'genuine Released acquires fresh priority and survives other contact loss',
    button([
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.released,
      ),
    ]),
    (r) {
      unawaited(
        r.cubit.setPedalSetup(
          r.cubit.state.pedalSetup.copyWith(
            external: r.cubit.state.pedalSetup.external.withJack(
              PedalCtrlJack.ctrl2,
              button([
                const ExternalActivation(
                  target: _chain,
                  condition: ExternalCondition.released,
                ),
              ]),
            ),
          ),
        ),
      );
      r
        ..clock.flushMicrotasks()
        ..sample(255)
        ..settle()
        ..sample(255, jack: PedalCtrlJack.ctrl2)
        ..settle()
        ..sample(0)
        ..settle();
      // A's true release is newer than B's still-held false predicate.
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..sample(0, jack: PedalCtrlJack.ctrl2, kind: PedalCtrlKind.none)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      unawaited(
        r.cubit.setPedalSetup(
          r.cubit.state.pedalSetup.copyWith(
            external: r.cubit.state.pedalSetup.external.withJack(
              PedalCtrlJack.ctrl2,
              button([
                const ExternalActivation(
                  target: _chain,
                  condition: ExternalCondition.held,
                ),
              ]),
            ),
          ),
        ),
      );
      r.clock.flushMicrotasks();
      // Reacquire A after the explicit setup edit retires old lifetimes.
      r
        ..sample(255)
        ..settle()
        ..sample(0)
        ..settle()
        ..sample(255, jack: PedalCtrlJack.ctrl2)
        ..settle()
        ..sample(0, jack: PedalCtrlJack.ctrl2, kind: PedalCtrlKind.none)
        ..settle();
      expect(looper.trackChainEnabled(0), isTrue);
      r
        ..sample(0, kind: PedalCtrlKind.none)
        ..settle();
      expect(looper.trackChainEnabled(0), isFalse);
    },
  );
  ExternalJackSetup heldPowerAndValue() => button(
    [
      const ExternalActivation(
        target: _chain,
        condition: ExternalCondition.held,
      ),
    ],
    parameters: [
      ExternalParameter(
        target: _param,
        active: .83,
        inactive: .17,
        condition: ExternalValueCondition.heldReleased,
      ),
    ],
  );

  void mixBoundary(_Rig r) {
    expect(
      looper.applyMixSettings(
        looper.mixSettingsSnapshot.copyWith(trackLevels: {0: .43}),
      ),
      EngineResult.ok,
    );
    r.settle();
  }

  for (final accepted in [true, false]) {
    check(
      'new ${accepted ? 'accepted' : 'refused'} press supersession '
      'is target-specific',
      heldPowerAndValue(),
      (r) {
        r
          ..sample(255)
          ..settle();
        engine.refuseRecipes = true;
        r.sample(0);
        expect(engine.refused, 2);
        engine.refuseRecipes = !accepted;
        r
          ..sample(255)
          ..settle();
        engine.refuseRecipes = false;
        mixBoundary(r);
        expect(looper.trackChainEnabled(0), accepted);
        expect(
          (looper.trackEffects(0).single as BuiltInEffect).params[0],
          closeTo(accepted ? .83 : .17, .0001),
        );
        r
          ..sample(0)
          ..settle();
        expect(looper.trackChainEnabled(0), isFalse);
        expect(
          (looper.trackEffects(0).single as BuiltInEffect).params[0],
          closeTo(.17, .0001),
        );
      },
    );
  }
  check(
    'accepted different target preserves older numeric and power cleanup',
    heldPowerAndValue(),
    (r) {
      r
        ..sample(255)
        ..settle();
      engine.refuseRecipes = true;
      r.sample(0);
      unawaited(
        r.cubit.setPedalSetup(
          r.cubit.state.pedalSetup.copyWith(
            external: r.cubit.state.pedalSetup.external.withJack(
              PedalCtrlJack.ctrl1,
              button([
                const ExternalActivation(
                  target: _slot,
                  condition: ExternalCondition.held,
                ),
              ]),
            ),
          ),
        ),
      );
      r.clock.flushMicrotasks();
      engine.refuseRecipes = false;
      r
        ..sample(255)
        ..settle();
      mixBoundary(r);
      expect(looper.trackChainEnabled(0), isFalse);
      expect(looper.trackEffects(0).single.enabled, isTrue);
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.17, .0001),
      );
    },
  );
  check(
    'MIDI release retry cannot retire a newer accepted press on same trigger',
    ExternalJackSetup.empty,
    (r) {
      r.bindMidi(id: 27);
      void midi(int value) {
        r
          ..midi.push(
            RawControllerInput(
              kind: ControllerSourceKind.midiCc,
              id: 27,
              value: value,
            ),
          )
          ..clock.flushMicrotasks();
      }

      midi(127);
      r.settle();
      final effect = looper.trackEffects(0).single as BuiltInEffect;
      expect(
        looper.setTrackEffects(
          channel: 0,
          effects: [
            effect.copyWith(params: [.66, ...effect.params.skip(1)]),
          ],
          chainEnabled: true,
        ),
        EngineResult.ok,
      );
      midi(0);
      midi(127);
      r.settle();
      expect(looper.trackChainEnabled(0), isTrue);
      midi(0);
      r.settle();
      expect(looper.trackChainEnabled(0), isFalse);
    },
  );
  check(
    'encoded NONE retires pending Press and never fires latching Change',
    const ExternalJackSetup(
      single: ExternalSwitchSetup(
        gestures: ControlGesturePair(
          press: ModeAction(InteractionMode.mute),
          hold: ModeAction(InteractionMode.custom),
        ),
      ),
    ),
    (r) {
      final parser = PedalLinkParser();
      void frame(PedalLinkMessage message) {
        parser.push(PedalLinkCodec.encode(message)).forEach(r.link.emit);
        r.clock.flushMicrotasks();
      }

      frame(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.switchPedal,
          value: 255,
        ),
      );
      frame(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.none,
          value: 0,
        ),
      );
      r.settle();
      expect(r.cubit.state.mode, InteractionMode.record);
      unawaited(
        r.cubit.setPedalSetup(
          r.cubit.state.pedalSetup.copyWith(
            external: r.cubit.state.pedalSetup.external.withJack(
              PedalCtrlJack.ctrl1,
              const ExternalJackSetup(
                single: ExternalSwitchSetup(
                  hardware: ExternalSwitchHardware.latching,
                  change: ModeAction(InteractionMode.mute),
                ),
              ),
            ),
          ),
        ),
      );
      r.clock.flushMicrotasks();
      frame(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.switchPedal,
          value: 0,
        ),
      );
      frame(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.switchPedal,
          value: 255,
        ),
      );
      r.settle();
      expect(r.cubit.state.mode, InteractionMode.mute);
      r.cubit.setMode(InteractionMode.record);
      frame(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.none,
          value: 0,
        ),
      );
      frame(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.expression,
          value: 128,
        ),
      );
      r.settle();
      expect(r.cubit.state.mode, InteractionMode.record);
    },
  );
  check(
    'master resolver reads the current desired value',
    ExternalJackSetup.empty,
    (r) {
      looper.setMasterGain(.37);
      expect(LooperRigReads(looper).value(const MasterGainTarget()), .37);
    },
  );

  check(
    'a pair link during the FX settle drops only the Input pan, and the '
    'FX value is released',
    ExternalJackSetup.empty,
    (r) {
      double drive() =>
          (looper.trackEffects(0).single as BuiltInEffect).params[0];
      r
        ..bindMidi(
          controls: [
            MidiParameterControl(
              key: _param.canonicalString(),
              low: .2,
              high: .8,
            ),
            MidiParameterControl(
              key: const InputPanTarget(0).canonicalString(),
              low: const InputPanTarget(0).fromDomain(-.5),
              high: const InputPanTarget(0).fromDomain(.5),
            ),
          ],
        )
        // The press is admitted; its FX receipt waits for the next callback.
        ..midi.push(
          const RawControllerInput(
            kind: ControllerSourceKind.midiCc,
            id: 21,
            value: 127,
          ),
        )
        ..clock.flushMicrotasks();
      unawaited(r.mix.setInputPair(input: 0, paired: true));
      r
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.inputSetup.pairs, contains(0));
      expect(drive(), closeTo(.8, .0001));
      // The accepted press owns the FX value, so what is saved is its
      // Released value, not the held one.
      final stored = decodeFxChain(
        r.store.values['track_fx_chain.0'] as String?,
      );
      expect(
        (stored.entries.single as BuiltInEffect).params.first,
        closeTo(.2, .0001),
      );
      r.midiValue(0);
      expect(drive(), closeTo(.2, .0001));
    },
  );

  check(
    'a pair link while MIDI work is queued drops only the Input pan',
    ExternalJackSetup.empty,
    (r) {
      double drive() =>
          (looper.trackEffects(0).single as BuiltInEffect).params[0];
      r
        ..bindMidi(id: 22)
        ..bindMidi(
          controls: [
            MidiParameterControl(
              key: _param.canonicalString(),
              low: .2,
              high: .8,
            ),
            MidiParameterControl(
              key: const InputPanTarget(0).canonicalString(),
              low: const InputPanTarget(0).fromDomain(-.5),
              high: const InputPanTarget(0).fromDomain(.5),
            ),
          ],
        )
        // A chain press holds the shared queue on its storage write.
        ..store.fxGate = Completer<void>()
        ..midiValue(127, id: 22)
        ..midi.push(
          const RawControllerInput(
            kind: ControllerSourceKind.midiCc,
            id: 21,
            value: 127,
          ),
        )
        ..clock.flushMicrotasks();
      unawaited(r.mix.setInputPair(input: 0, paired: true));
      r
        ..settle()
        ..store.fxGate!.complete()
        ..clock.flushMicrotasks()
        ..settle();
      expect(looper.inputSetup.pairs, contains(0));
      expect(drive(), closeTo(.8, .0001));
    },
  );

  check(
    'a pair link while an External press saves its FX drops only the Input '
    'pan',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: _param,
          active: .8,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
        ExternalParameter(
          target: const TrackVolumeTarget(0),
          active: const TrackVolumeTarget(0).fromDomain(.6),
          inactive: const TrackVolumeTarget(0).fromDomain(.3),
          condition: ExternalValueCondition.heldReleased,
        ),
        ExternalParameter(
          target: const InputPanTarget(0),
          active: const InputPanTarget(0).fromDomain(.5),
          inactive: const InputPanTarget(0).fromDomain(-.5),
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      // The press's FX save waits in storage while the link lands.
      r
        ..store.fxGate = Completer<void>()
        ..sample(255)
        ..settle();
      unawaited(r.mix.setInputPair(input: 0, paired: true));
      r.settle();
      expect(looper.inputSetup.pairs, contains(0));
      r
        ..store.fxGate!.complete()
        ..clock.flushMicrotasks()
        ..settle();
      expect(
        (looper.trackEffects(0).single as BuiltInEffect).params[0],
        closeTo(.8, .0001),
      );
      // The track level in the same press still lands.
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(.6, 1e-6));
    },
  );

  check(
    'an unrelated pair link keeps another jack expression baseline',
    ExternalJackSetup(
      type: ExternalJackType.expression,
      expression: ExternalExpressionSetup(
        calibration: ExpressionCalibration(heel: 0, toe: 255),
        mappings: [ExpressionMapping(target: _param)],
      ),
    ),
    (r) {
      double drive() =>
          (looper.trackEffects(0).single as BuiltInEffect).params[0];
      r
        ..sample(0, kind: PedalCtrlKind.expression)
        ..sample(255, kind: PedalCtrlKind.expression)
        ..settle();
      expect(drive(), closeTo(1, .0001));
      unawaited(r.mix.setInputPair(input: 0, paired: true));
      r.settle();
      expect(looper.inputSetup.pairs, contains(0));
      // The pair link retired Input pan, which this jack does not map: its
      // first move after the link applies.
      r
        ..sample(51, kind: PedalCtrlKind.expression)
        ..settle();
      expect(drive(), closeTo(51 / 255, .0001));
    },
  );

  check(
    'with the power-off dialog open, an expression sweep and a MIDI value '
    'land while Record is refused',
    ExternalJackSetup(
      type: ExternalJackType.expression,
      expression: ExternalExpressionSetup(
        calibration: ExpressionCalibration(heel: 0, toe: 255),
        mappings: [ExpressionMapping(target: _param)],
      ),
    ),
    (r) {
      double drive() =>
          (looper.trackEffects(0).single as BuiltInEffect).params[0];
      r
        ..bindMidi(
          id: 22,
          target: const MasterGainTarget().canonicalString(),
          low: .2,
          high: .6,
        )
        ..sample(0, kind: PedalCtrlKind.expression)
        ..settle()
        ..powerOffUp = true
        ..sample(102, kind: PedalCtrlKind.expression)
        ..settle();
      expect(drive(), closeTo(102 / 255, .0001));
      r.midiValue(127, id: 22);
      expect(looper.masterGain, closeTo(.6, 1e-9));
      // Perf-arm's refusal is pinned in control_cubit_test.
      r.cubit.recPlay();
      r.settle();
      expect(
        looper.state.tracks.any((track) => track.isCapturing || track.pending),
        isFalse,
      );
    },
  );

  check(
    'a stored MIDI level mapping with a literal 1.0 top lands unity gain',
    ExternalJackSetup.empty,
    (r) {
      r.midiValue(127, id: 30);
      expect(
        looper.mixSettingsSnapshot.trackLevels[0] ?? 1,
        closeTo(1.0, 1e-6),
      );
      r.midiValue(0, id: 30);
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(0, 1e-6));
      r.midiValue(127, id: 30);
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(1.0, 1e-6));
    },
    initialMidiRaw: jsonEncode({
      'version': 1,
      'enabled': true,
      'mappings': [
        MidiMapping(
          id: 'stored',
          source: MidiSource(
            device: 'test-midi',
            kind: ControllerSourceKind.midiCc,
            number: 30,
          ),
          behavior: MidiBehavior.continuous,
          controls: [
            MidiParameterControl(
              key: const TrackVolumeTarget(0).canonicalString(),
              low: 0,
              high: 1,
            ),
          ],
        ).toJson(),
      ],
    }),
  );

  check(
    'a literal 1.0 top authored on Track volume plays, shows and stores '
    'unity',
    ExternalJackSetup.empty,
    (r) {
      const volume = TrackVolumeTarget(0);
      r
        ..bindMidi(
          controls: [
            MidiParameterControl(
              key: volume.canonicalString(),
              low: 0,
              high: 1,
            ),
          ],
          behavior: MidiBehavior.continuous,
        )
        ..midiValue(127);
      expect(looper.mixSettingsSnapshot.trackLevels[0], closeTo(1.0, 1e-6));
      final control =
          r.cubit.state.midiMappings.mappings.single.controls.single
              as MidiParameterControl;
      expect(control.high, volume.mappingTop);
      final stored = MidiMappingSet.fromJson(
        (jsonDecode(r.store.values['midi.configuration']! as String)
            as Map<String, dynamic>)['mappings'],
      );
      expect(
        (stored.mappings.single.controls.single as MidiParameterControl).high,
        volume.mappingTop,
      );
    },
  );

  check(
    'with the power-off dialog open, a held External value survives looper '
    'state, and the encoder still moves master gain until the flush',
    button(
      [],
      parameters: [
        ExternalParameter(
          target: _param,
          active: .8,
          inactive: .2,
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
    (r) {
      double drive() =>
          (looper.trackEffects(0).single as BuiltInEffect).params[0];
      r
        ..sample(255)
        ..settle();
      expect(drive(), closeTo(.8, .0001));
      r.powerOffUp = true;
      // A looper state change while the dialog is up.
      unawaited(r.mix.setTrackPan(.3));
      r.settle();
      expect(looper.mixSettingsSnapshot.trackPans[0], closeTo(.3, 1e-6));
      expect(drive(), closeTo(.8, .0001), reason: 'the hold is kept');
      final before = looper.masterGain;
      r.cubit.encoderTurned(-8);
      expect(looper.masterGain, lessThan(before));
      final turned = looper.masterGain;
      unawaited(r.cubit.flushMidiConfiguration(retireControls: true));
      r
        ..settle()
        ..cubit.encoderTurned(-8);
      expect(looper.masterGain, turned, reason: 'the flush suspends input');
    },
  );

  // A control keeps its own memory of on and off, so a chain it switched on
  // can be held off for room behind its back.
  group('a chain held off for room after its control switched it on '
      '(SEG-153)', () {
    const address = FxAddress(stage: FxStage.track, index: 1);
    const chain = FxChainTarget(address);

    List<TrackEffect> overdrives(int count) => [
      for (var i = 0; i < count; i++)
        BuiltInEffect(type: TrackEffectType.overdrive, slotId: 'o$i'),
    ];

    void chainOf(_Rig r, int channel, int count) {
      looper.setTrackEffects(
        channel: channel,
        chainEnabled: true,
        effects: overdrives(count),
      );
      r.settle();
    }

    /// Track 1 takes the room track 2's chain had, so that one is held off.
    void hold(_Rig r) {
      const first = FxAddress(stage: FxStage.track);
      var count = 1;
      while (looper.fxGrowthNs(
            {first: overdrives(count)},
            chainSwitches: {first: true},
          ) <=
          looper.fxRoomNs) {
        count++;
      }
      chainOf(r, 0, count);
      expect(looper.state.fxHeld, {address});
      expect(looper.trackChainEnabled(1), isTrue);
    }

    void switchedOn(_Rig r, void Function() press) {
      chainOf(r, 1, 1);
      looper.setTrackChainEnabled(channel: 1, enabled: false);
      r.settle();
      press();
      expect(looper.trackChainEnabled(1), isTrue);
      expect(looper.fxChainHeld(address), isFalse);
      hold(r);
    }

    for (final (low, high) in [(0.0, 1.0), (1.0, 0.0)]) {
      check(
        'a MIDI toggle ($low to $high) asks for on: refused without room, '
        'never saved as off',
        ExternalJackSetup.empty,
        (r) {
          void press() => r
            ..midiValue(127)
            ..midiValue(0);
          r.bindMidi(
            target: chain.canonicalString(),
            low: low,
            high: high,
            behavior: MidiBehavior.toggle,
          );
          switchedOn(r, () {
            press();
            // The swapped one sends off first.
            if (high == 0) press();
          });

          for (var refused = 1; refused <= 2; refused++) {
            press();
            expect(looper.trackChainEnabled(1), isTrue);
            expect(looper.fxChainHeld(address), isTrue);
            expect(r.cubit.state.footFxFailure, refused);
            expect(r.cubit.state.footFxRefusal, FootFxRefusal.noRoom);
          }

          // With room it comes back, and the next press switches it off.
          chainOf(r, 0, 0);
          press();
          expect(looper.trackChainEnabled(1), isTrue);
          expect(looper.fxChainHeld(address), isFalse);
          press();
          expect(looper.trackChainEnabled(1), isFalse);
          expect(r.cubit.state.footFxFailure, 2);
        },
      );
    }

    for (final condition in [ExternalCondition.on, ExternalCondition.off]) {
      check(
        'an external switch ($condition) asks for on: refused without room, '
        'never saved as off',
        button([ExternalActivation(target: chain, condition: condition)]),
        (r) {
          void press() => r
            ..sample(255)
            ..settle()
            ..sample(0)
            ..settle();
          switchedOn(r, () {
            press();
            // The swapped one sends off first.
            if (condition == ExternalCondition.off) press();
          });

          for (var refused = 1; refused <= 2; refused++) {
            press();
            expect(looper.trackChainEnabled(1), isTrue);
            expect(looper.fxChainHeld(address), isTrue);
            expect(r.cubit.state.footFxFailure, refused);
            expect(r.cubit.state.footFxRefusal, FootFxRefusal.noRoom);
          }

          // With room it comes back, and the next press switches it off.
          chainOf(r, 0, 0);
          press();
          expect(looper.trackChainEnabled(1), isTrue);
          expect(looper.fxChainHeld(address), isFalse);
          press();
          expect(looper.trackChainEnabled(1), isFalse);
          expect(r.cubit.state.footFxFailure, 2);
        },
      );
    }

    check(
      'an external switch held down still returns it to its released value',
      button(const [
        ExternalActivation(target: chain, condition: ExternalCondition.held),
      ]),
      (r) {
        switchedOn(
          r,
          () => r
            ..sample(255)
            ..settle(),
        );
        r
          ..sample(0)
          ..settle();
        expect(looper.trackChainEnabled(1), isFalse);
        expect(r.cubit.state.footFxFailure, 0);
      },
    );

    check(
      'a MIDI control held down still returns it to its released value',
      ExternalJackSetup.empty,
      (r) {
        r.bindMidi(target: chain.canonicalString());
        switchedOn(r, () => r.midiValue(127));
        r.midiValue(0);
        expect(looper.trackChainEnabled(1), isFalse);
        expect(r.cubit.state.footFxFailure, 0);
      },
    );
  });

  group('what an external control did reaches the top bar (SEG-116)', () {
    List<ExternalFeedback> listen(_Rig r) {
      final seen = <ExternalFeedback>[];
      r.cubit.externalFeedback.listen(seen.add);
      return seen;
    }

    check(
      'a CTRL press names the action it ran, and a locked press nothing',
      const ExternalJackSetup(
        single: ExternalSwitchSetup(
          gestures: ControlGesturePair(
            press: CommandAction(ControlCommand.newLoop),
          ),
        ),
      ),
      (r) {
        final seen = listen(r);
        r
          ..sample(255)
          ..settle()
          ..sample(0)
          ..settle();
        expect(seen, [
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
            ],
          ),
        ]);
        r
          ..powerOffUp = true
          ..sample(255)
          ..settle();
        expect(seen, hasLength(1));
      },
    );

    check(
      'a MIDI action is named once it ran; one this build cannot run is not',
      ExternalJackSetup.empty,
      (r) {
        final seen = listen(r);
        r
          ..bindMidi(controls: [MidiActionControl(key: 'session:save')])
          ..midiValue(127)
          ..midiValue(0);
        expect(seen, [
          ExternalFeedback(
            actions: const [
              ExternalActionResult(
                CommandAction(ControlCommand.saveSession),
                [],
              ),
            ],
          ),
        ]);
        r
          ..bindMidi(id: 22, controls: [MidiActionControl(key: 'nope:nope')])
          ..midiValue(127, id: 22);
        expect(seen, hasLength(1));
      },
    );

    check(
      'one MIDI reading combines its action and all landed target values',
      ExternalJackSetup.empty,
      (r) {
        final seen = listen(r);
        r
          ..bindMidi(
            controls: [
              MidiActionControl(key: 'command:tap-tempo'),
              MidiParameterControl(
                key: const TrackPanTarget(0).canonicalString(),
                low: 0,
                high: 1,
              ),
              MidiParameterControl(
                key: const TrackPanTarget(1).canonicalString(),
                low: 0,
                high: 1,
              ),
            ],
          )
          ..midiValue(127);
        expect(seen, [
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.tapTempo), []),
            ],
            values: {const TrackPanTarget(0): 1, const TrackPanTarget(1): 1},
          ),
        ]);
      },
    );

    check(
      'landed MIDI feedback is reported when FX persistence fails',
      ExternalJackSetup.empty,
      (r) {
        final seen = listen(r);
        r
          ..bindMidi(
            controls: [
              MidiActionControl(key: 'command:tap-tempo'),
              MidiParameterControl(
                key: _param.canonicalString(),
                low: 0,
                high: 1,
              ),
            ],
          )
          ..store.failFx = true
          ..midiValue(127);
        expect(engine.taps, 1);
        expect(seen, [
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.tapTempo), []),
            ],
            values: {_param: 1},
          ),
        ]);
      },
    );

    check(
      'a Selected-track action names the track it hit',
      const ExternalJackSetup(
        single: ExternalSwitchSetup(
          gestures: ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.mute,
              scope: SelectedTrackScope(),
            ),
          ),
        ),
      ),
      (r) {
        final seen = listen(r);
        r
          ..sample(255)
          ..settle();
        expect(seen, [
          ExternalFeedback(
            actions: const [
              ExternalActionResult(
                TrackOperationAction(
                  operation: TrackOperation.mute,
                  scope: SelectedTrackScope(),
                ),
                [0],
              ),
            ],
          ),
        ]);
      },
    );

    check(
      'a switch with no action says what it turned on, then off',
      button([
        const ExternalActivation(
          target: _chain,
          condition: ExternalCondition.held,
        ),
      ]),
      (r) {
        final seen = listen(r);
        r
          ..sample(255)
          ..settle();
        expect(seen, hasLength(1));
        expect(seen.single.powers[_chain], isTrue);
        r
          ..sample(0)
          ..settle();
        expect(seen.last.powers[_chain], isFalse);
      },
    );

    check(
      'one physical switch press combines its action and target change',
      ExternalJackSetup(
        single: ExternalSwitchSetup(
          gestures: const ControlGesturePair(
            press: CommandAction(ControlCommand.newLoop),
          ),
          controls: ExternalControls(
            activations: const [
              ExternalActivation(
                target: _chain,
                condition: ExternalCondition.held,
              ),
            ],
          ),
        ),
      ),
      (r) {
        final seen = listen(r);
        r
          ..sample(255)
          ..settle();
        expect(looper.trackChainEnabled(0), isTrue);
        expect(seen, hasLength(1));
        expect(
          seen.single.actions.single.action,
          const CommandAction(ControlCommand.newLoop),
        );
        expect(seen.single.powers[_chain], isTrue);
      },
    );

    check(
      'an expression pedal reports the value it wrote, normalized',
      ExternalJackSetup(
        type: ExternalJackType.expression,
        expression: ExternalExpressionSetup(
          calibration: ExpressionCalibration(heel: 0, toe: 255),
          mappings: [ExpressionMapping(target: _room)],
        ),
      ),
      (r) {
        expect(
          looper.setTrackEffects(channel: 0, effects: [_reverb()]),
          EngineResult.ok,
        );
        r.settle();
        final seen = listen(r);
        r
          ..sample(0, kind: PedalCtrlKind.expression)
          ..sample(255, kind: PedalCtrlKind.expression)
          ..settle();
        expect(seen, [
          ExternalFeedback(values: {_room: 1}),
        ]);
        r
          ..sample(0, kind: PedalCtrlKind.expression)
          ..settle();
        expect(seen.last, ExternalFeedback(values: {_room: 0}));
      },
    );

    check('a MIDI value reports the value it sent', ExternalJackSetup.empty, (
      r,
    ) {
      final seen = listen(r);
      r
        ..bindMidi(target: const TrackPanTarget(0).canonicalString())
        ..midiValue(127);
      expect(seen, [
        ExternalFeedback(values: {const TrackPanTarget(0): 1}),
      ]);
    });
  });
}
