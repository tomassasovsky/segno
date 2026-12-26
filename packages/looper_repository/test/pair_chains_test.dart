import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

/// The effects of a linked stereo input pair (SEG-256): the left input's
/// chain runs on both inputs, the right's own is kept for when they are
/// unlinked.
///
/// 2,440 ns a frame at 96 kHz / 64 frames, of a budget of 6,834: two fit on
/// the callback and a third does not.
List<TrackEffect> _big() => [
  for (final type in [
    TrackEffectType.dualOctaver,
    TrackEffectType.wah,
    TrackEffectType.compressor,
    TrackEffectType.overdrive,
    TrackEffectType.ampCab,
    TrackEffectType.chorus,
    TrackEffectType.roomVerb,
    TrackEffectType.modeDelay,
    TrackEffectType.eq,
  ])
    BuiltInEffect(type: type, placement: FxPlacement.pre),
];

BuiltInEffect _fx(TrackEffectType type) =>
    BuiltInEffect(type: type, placement: FxPlacement.pre);

const TrackEffectType _drive = TrackEffectType.overdrive;
const TrackEffectType _echo = TrackEffectType.delay;
const TrackEffectType _reverb = TrackEffectType.reverb;

const _plugin = PluginEffect(
  ref: PluginRef(format: PluginFormat.vst3, id: 'm'),
  placement: FxPlacement.pre,
  paramValues: {300: 0.25},
);

const _running = le.EngineSnapshot(
  isRunning: true,
  sampleRate: 96000,
  bufferFrames: 64,
  inputChannels: 8,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: [
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
    le.TrackSnapshot.empty(),
  ],
);

FxAddress _input(int index) => FxAddress(stage: FxStage.input, index: index);

/// Hands out a plugin instance of its own for every load.
class _Engine extends FakeAudioEngine {
  int loads = 0;

  /// How many loads succeed; those after it fail.
  int maxLoads = 100;

  /// Instances that refuse a state they are given.
  final Set<String> refusesState = {};

  @override
  le.PluginSlotHandle? preparePlugin({required String pluginId}) {
    super.preparePlugin(pluginId: pluginId);
    if (loads >= maxLoads) return null;
    return le.MockPluginSlotHandle('plugin-${loads++}');
  }

  @override
  le.EngineResult pluginStateSet(le.PluginSlotHandle slot, Uint8List state) {
    super.pluginStateSet(slot, state);
    return refusesState.contains((slot as le.MockPluginSlotHandle).pluginId)
        ? le.EngineResult.unsupported
        : le.EngineResult.ok;
  }
}

void main() {
  late _Engine engine;
  late LooperRepository repo;

  setUp(() {
    engine = _Engine()..nextSnapshot = _running;
    repo = LooperRepository(engine: engine);
    addTearDown(repo.dispose);
  });

  void start() => expect(
    repo.startEngine(const EngineConfig(sampleRate: 96000)),
    EngineResult.ok,
  );

  EngineResult link(int input) => repo.setInputPair(input: input, paired: true);
  EngineResult unlink(int input) =>
      repo.setInputPair(input: input, paired: false);

  le.FxRecipe recipe(int input) =>
      engine.recipes[(le.FxOwner.monitor, input, 0)]!;
  List<le.TrackEffectType> running(int input) => [
    for (final slot in recipe(input).slots) slot.type,
  ];

  /// Both inputs of the pair at [left] run the same thing.
  void expectAlike(int left) {
    final (a, b) = (recipe(left), recipe(left + 1));
    expect(running(left + 1), running(left));
    expect(b.enabled, a.enabled);
    for (var i = 0; i < a.slots.length; i++) {
      expect(b.slots[i].params, a.slots[i].params);
      expect(b.slots[i].enabled, a.slots[i].enabled);
      expect(b.slots[i].instance, a.slots[i].instance);
    }
  }

  group('a linked pair', () {
    setUp(() {
      start();
      repo
        ..setMonitorEffects(input: 0, effects: [_fx(_drive)])
        ..setMonitorEffects(input: 1, effects: [_fx(_reverb)]);
    });

    test('runs the left chain on both, keeps the right input’s own, and '
        'gives it back when unlinked', () {
      final own = repo.monitorEffects(1);
      expect(link(0), EngineResult.ok);
      expect(running(0), [le.TrackEffectType.overdrive]);
      expectAlike(0);
      expect(repo.monitorEffects(1), own);
      expect(repo.allMonitors()[1]!.effects, own);

      expect(unlink(0), EngineResult.ok);
      expect(running(0), [le.TrackEffectType.overdrive]);
      expect(running(1), [le.TrackEffectType.reverb]);
      expect(repo.monitorEffects(1), own);
    });

    test('linking and unlinking change no monitor mode', () {
      repo.setMonitorInputMode(input: 0, mode: MonitorMode.on);
      link(0);
      expect(repo.monitorMode(1), MonitorMode.off);
      unlink(0);
      expect(repo.monitorMode(0), MonitorMode.on);
      expect(repo.monitorMode(1), MonitorMode.off);
    });

    test('every edit reaches both', () {
      link(0);
      repo.setMonitorEffects(
        input: 0,
        effects: [...repo.monitorEffects(0), _fx(_echo)],
      );
      expect(running(0), hasLength(2));
      expectAlike(0);
      repo.setMonitorEffects(
        input: 0,
        effects: repo.monitorEffects(0).reversed.toList(),
      );
      expect(running(0).first, le.TrackEffectType.delay);
      expectAlike(0);

      expect(
        repo.setMonitorEffectParam(input: 0, index: 0, param: 1, value: 0.7),
        EngineResult.ok,
      );
      expect(engine.monitorFxParam[(0, 0, 1)], 0.7);
      expect(engine.monitorFxParam[(1, 0, 1)], 0.7);
      repo.setMonitorEffectEnabled(input: 0, index: 1, enabled: false);
      expect(engine.monitorFxEnabled[(0, 1)], isFalse);
      expect(engine.monitorFxEnabled[(1, 1)], isFalse);
      repo.setMonitorChainEnabled(input: 0, enabled: false);
      expect(engine.monitorFxChainEnabled, {0: false, 1: false});

      repo.setMonitorEffects(input: 0, effects: const []);
      expect(running(0), isEmpty);
      expect(running(1), isEmpty);
      expect(repo.monitorEffects(1), hasLength(1));
    });

    test('an edit of the resting chain is kept and not heard', () {
      link(0);
      final calls = engine.calls.length;
      final own = [_fx(_reverb), _fx(_echo)];
      expect(repo.setMonitorEffects(input: 1, effects: own), EngineResult.ok);
      repo
        ..setMonitorEffectParam(input: 1, index: 0, param: 0, value: 0.9)
        ..setMonitorChainEnabled(input: 1, enabled: false);
      expect(engine.calls.skip(calls).where((c) => c.contains('Fx')), isEmpty);
      unlink(0);
      expect(running(1), [le.TrackEffectType.reverb, le.TrackEffectType.delay]);
      expect(recipe(1).slots.first.params.first, 0.9);
      expect(recipe(1).enabled, isFalse);
    });

    test('a right input with no effects of its own is clean again', () {
      repo.setMonitorEffects(input: 1, effects: const []);
      link(0);
      expectAlike(0);
      unlink(0);
      expect(running(1), isEmpty);
    });

    test('an edit while either side is still taking the last one touches '
        'neither', () {
      link(0);
      engine.publishRecipes = false;
      repo.setMonitorEffects(input: 0, effects: [_fx(_echo)]);
      engine.publishRecipe((le.FxOwner.monitor, 0, 0));
      final calls = engine.calls.length;
      for (final result in [
        repo.setMonitorEffects(input: 0, effects: [_fx(_reverb)]),
        repo.setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.9),
        repo.setMonitorEffectEnabled(input: 0, index: 0, enabled: false),
        repo.setMonitorChainEnabled(input: 0, enabled: false),
      ]) {
        expect(result, EngineResult.notReady);
      }
      expect(engine.calls.skip(calls).where((c) => c.contains('Fx')), isEmpty);
      expect(running(0), [le.TrackEffectType.delay]);
      expectAlike(0);
    });

    test('linked while an edit of the right input is landing, it follows '
        'once that landed', () async {
      engine.publishRecipes = false;
      repo.setMonitorEffects(input: 1, effects: [_fx(_echo)]);
      expect(link(0), EngineResult.ok);
      expect(running(1), [le.TrackEffectType.delay]);
      expect(repo.fxRecipesSettled, isFalse);
      engine
        ..publishRecipes = true
        ..publishRecipe((le.FxOwner.monitor, 1, 0));
      expect(await repo.settleMixSettings(), EngineResult.ok);
      expect(await repo.settleFxRecipes(), EngineResult.ok);
      expect(running(1), [le.TrackEffectType.overdrive]);
      expect(repo.monitorEffects(1).single, _isType(_echo));
    });

    test('a take of the pair records the pair’s effects on both sides, and '
        'keeps them once it is unlinked', () {
      link(0);
      repo
        ..setLaneInput(channel: 0, lane: 0, inputChannel: 0)
        ..setLaneCount(channel: 0, count: 2)
        ..setLaneInput(channel: 0, lane: 1, inputChannel: 1)
        ..record();
      expect(engine.lastRecordImage!.heardLanes, {0, 1});
      for (final lane in [0, 1]) {
        expect(repo.laneEffects(0, lane).single, _isType(_drive));
      }
      unlink(0);
      for (final lane in [0, 1]) {
        expect(repo.laneEffects(0, lane).single, _isType(_drive));
        expect(engine.laneSources[(0, lane)], le.LaneSource.heard);
      }
      expect(running(1), [le.TrackEffectType.reverb]);
    });
  });

  test('a take waits for a right input that does not play the pair’s chain '
      'yet', () {
    start();
    repo
      ..setMonitorEffects(input: 0, effects: [_fx(_drive)])
      ..setLaneInput(channel: 0, lane: 0, inputChannel: 1);
    engine.nextRecipeResult = le.EngineResult.notReady;
    expect(link(0), EngineResult.ok);
    expect(repo.mixSettingsSettled, isTrue);
    expect(repo.record(), EngineResult.notReady);
    expect(engine.calls, isNot(contains('record')));
    engine.nextRecipeResult = le.EngineResult.ok;
    expect(repo.record(), EngineResult.ok);
    expect(running(1), [le.TrackEffectType.overdrive]);
    expect(repo.laneEffects(0, 0).single, _isType(_drive));
  });

  test('a pair with nothing on it leaves its takes dry, whatever the right '
      'input has of its own', () {
    start();
    repo.setMonitorEffects(input: 1, effects: [_fx(_reverb)]);
    link(0);
    repo
      ..setLaneInput(channel: 0, lane: 0, inputChannel: 1)
      ..record();
    expect(repo.laneEffects(0, 0), isEmpty);
  });

  test('a pair linked before the start runs on both', () {
    repo.setMonitorEffects(input: 0, effects: [_fx(_drive)]);
    start();
    link(0);
    repo
      ..setMonitorEffects(input: 1, effects: [_fx(_reverb)])
      ..stopEngine();
    engine.recipes.clear();
    start();
    expect(running(0), [le.TrackEffectType.overdrive]);
    expectAlike(0);
    expect(repo.monitorEffects(1).single, _isType(_reverb));
  });

  group('plugins', () {
    setUp(() {
      start();
      repo.setMonitorEffects(input: 0, effects: [_plugin]);
      link(0);
    });

    test('the right input has an instance of its own, at the same '
        'settings', () {
      final left = recipe(0).slots.single.plugin;
      final right = recipe(1).slots.single.plugin;
      expect(right, isNotNull);
      expect(right, isNot(left));
      expect(
        [
          for (final set in engine.preparedPluginParams)
            if (set.slot == right) (set.paramId, set.value),
        ],
        [(300, 0.25)],
      );
      repo.setMonitorPluginParam(input: 0, index: 0, paramId: 300, value: 0.4);
      expect([
        for (final set in engine.pluginParamSets)
          if (set.paramId == 300 && set.value == 0.4) set.slot,
      ], unorderedEquals([left, right]));
    });

    test('linking copies what the left plugin’s own window set, and keeps '
        'what the right’s did for when it comes back', () {
      unlink(0);
      repo.setMonitorEffects(input: 1, effects: [_plugin]);
      engine
        ..nextState = Uint8List.fromList([1, 2, 3])
        ..stateSets.clear();
      link(0);
      expect(engine.stateSets, [
        [1, 2, 3],
      ]);
      final own = repo.monitorEffects(1).single as PluginEffect;
      expect(own.state, 'AQID');
      engine.stateSets.clear();
      unlink(0);
      expect(engine.stateSets, [
        [1, 2, 3],
      ]);
    });

    test('closing the plugin’s window hands its settings to the right '
        'input’s', () {
      engine
        ..nextState = Uint8List.fromList([4])
        ..stateSets.clear();
      repo.closeMonitorPluginEditor(input: 0, index: 0);
      expect(engine.stateSets, [
        [4],
      ]);
    });

    test('one that does not load for the right input shows as unavailable '
        'while the pair is linked', () {
      bool unavailable() =>
          (repo.monitorEffects(0).single as PluginEffect).unavailable;
      expect(unavailable(), isFalse);
      unlink(0);
      engine.maxLoads = engine.loads;
      link(0);
      expect(recipe(0).slots.single.plugin, isNotNull);
      expect(recipe(1).slots.single.plugin, isNull);
      expect(unavailable(), isTrue);
      unlink(0);
      expect(unavailable(), isFalse);
    });

    test('one that refuses the left’s settings is left out, and the pair '
        'stays editable', () async {
      unlink(0);
      engine
        ..nextState = Uint8List.fromList([1])
        ..refusesState.add('plugin-${engine.loads}');
      link(0);
      expect(await repo.settleFxRecipes(), EngineResult.ok);
      expect(recipe(1).slots.single.plugin, isNull);
      expect(
        (repo.monitorEffects(0).single as PluginEffect).unavailable,
        isTrue,
      );
      expect(
        repo.setMonitorChainEnabled(input: 0, enabled: false),
        EngineResult.ok,
      );
    });

    test('its window hands on what the host may set, and linking keeps what '
        'the app set', () {
      unlink(0);
      engine.nextParamInfos = [
        for (final (id, flags) in [(300, 0x01), (301, 0x00)])
          le.PluginParamInfo(
            id: id,
            name: '$id',
            unit: '',
            min: 0,
            max: 1,
            def: 0.5,
            stepCount: 0,
            flags: flags,
          ),
      ];
      repo.setMonitorEffects(
        input: 0,
        effects: [_plugin.copyWith(state: 'AQ==')],
      );
      // The plugin reads back another value than it was sent.
      engine.nextParamValues[300] = 0.9;
      link(0);
      final right = recipe(1).slots.single.plugin;
      expect(
        engine.preparedPluginParams.lastWhere((set) => set.slot == right).value,
        0.25,
      );
      engine
        ..pluginParamSets.clear()
        ..nextParamValues[300] = 0.7
        ..nextParamValues[301] = 0.1;
      repo.refreshMonitorPluginParams(input: 0, index: 0);
      expect(
        [
          for (final set in engine.pluginParamSets)
            (set.slot, set.paramId, set.value),
        ],
        [(right, 300, 0.7)],
      );
    });

    test('an edit beside it keeps both instances; unlinking leaves the '
        'left’s', () {
      final left = recipe(0).slots.single.plugin;
      final right = recipe(1).slots.single.plugin;
      repo.setMonitorEffects(
        input: 0,
        effects: [...repo.monitorEffects(0), _fx(_drive)],
      );
      expect(recipe(0).slots.first.plugin, left);
      expect(recipe(1).slots.first.plugin, right);
      unlink(0);
      expect(recipe(0).slots.first.plugin, left);
      expect(running(1), isEmpty);
    });
  });

  group('the effects budget', () {
    test('counts the pair twice, and the resting chain not at all', () {
      start();
      repo
        ..setMonitorEffects(input: 0, effects: _big())
        ..setMonitorEffects(input: 1, effects: [_fx(_reverb)]);
      final one = fxChainCostNs(_big());
      link(0);
      expect(repo.fxCostNs, 2 * one);
      // So does an edit that is asked about.
      expect(repo.fxGrowthNs({_input(0): const []}), -2 * one);
      expect(repo.fxGrowthNs({_input(1): _big()}), 0);
    });

    test('a pair that does not fit is not linked, and nothing changes', () {
      start();
      repo
        ..setMonitorEffects(input: 0, effects: _big())
        ..setMonitorEffects(input: 2, effects: _big())
        ..setMonitorEffects(input: 1, effects: [_fx(_reverb)]);
      final cost = repo.fxCostNs;
      final calls = engine.calls.length;
      expect(link(0), EngineResult.capacity);
      expect(repo.inputSetup.pairs, isEmpty);
      expect(engine.calls.skip(calls), isEmpty);
      expect(repo.fxCostNs, cost);
      expect(repo.state.fxHeld, isEmpty);
      expect(running(1), [le.TrackEffectType.reverb]);
    });

    test('an own chain that does not fit when it comes back is held alone, '
        'and kept', () {
      start();
      repo.setMonitorEffects(input: 2, effects: _big());
      link(0);
      repo
        ..setMonitorEffects(input: 0, effects: [_fx(_drive)])
        ..setMonitorEffects(input: 1, effects: [..._big(), ..._big()]);
      expect(unlink(0), EngineResult.ok);
      expect(repo.state.fxHeld, {_input(1)});
      expect(repo.state.fxHoldNotice, [_input(1)]);
      expect(recipe(1).enabled, isFalse);
      expect(recipe(0).enabled, isTrue);
      expect(recipe(2).enabled, isTrue);
      expect(repo.monitorEffects(1), isNotEmpty);
      expect(repo.monitorChainEnabled(1), isTrue);
    });

    // The switch as last sent: with the recipe, or on its own after it.
    bool chainOn(int input) =>
        engine.monitorFxChainEnabled[input] ?? recipe(input).enabled;

    void expectBothHeld(int left) {
      expect(repo.state.fxHeld, {_input(left)});
      expect(repo.state.fxHoldNotice, [_input(left)]);
      for (final input in [left, left + 1]) {
        final on = engine.monitorFxChainEnabled[input] ?? recipe(input).enabled;
        expect(on, isFalse, reason: 'input $input');
        expect(recipe(input).slots, hasLength(9));
      }
      expect(repo.monitorEffects(left), hasLength(9));
      expect(repo.monitorChainEnabled(left), isTrue);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
    }

    /// Every setting a boot restores: a pair on inputs 3 and 4, whose chain
    /// fits once beside the one on input 1, but not twice.
    void restoreChains() => repo
      ..setMonitorEffects(input: 0, effects: _big())
      ..setMonitorEffects(input: 2, effects: _big())
      ..setMonitorEffects(input: 3, effects: [_fx(_reverb)]);
    EngineResult restorePair() => repo.applyMixSettings(
      repo.mixSettingsSnapshot.copyWith(
        inputSetup: InputSetup().withPair(2, paired: true),
      ),
    );

    test('a pair restored onto the running engine is held on both sides '
        'together', () {
      start();
      restoreChains();
      expect(restorePair(), EngineResult.ok);
      expectBothHeld(2);
    });

    test('two pairs restored at once hold only what has no room', () {
      start();
      repo
        ..setMonitorEffects(input: 2, effects: _big())
        ..setMonitorEffects(input: 4, effects: _big());
      expect(
        repo.applyMixSettings(
          repo.mixSettingsSnapshot.copyWith(
            inputSetup: InputSetup()
                .withPair(2, paired: true)
                .withPair(4, paired: true),
          ),
        ),
        EngineResult.ok,
      );
      expect(repo.inputSetup.pairs.keys, [2, 4]);
      expectBothHeld(4);
      expect(chainOn(2), isTrue);
      expect(chainOn(3), isTrue);
    });

    test('a chain restored onto a pair already linked is held the same '
        'way', () {
      start();
      expect(restorePair(), EngineResult.ok);
      restoreChains();
      expectBothHeld(2);
    });

    test('a start with a linked pair that does not fit loads everything and '
        'holds both sides together', () {
      restoreChains();
      expect(restorePair(), EngineResult.ok);
      start();
      expectBothHeld(2);
      expect(recipe(0).enabled, isTrue);
      expect(repo.monitorEffects(3), hasLength(1));

      // With room again, both come back.
      repo.setMonitorEffects(input: 0, effects: const []);
      expect(
        repo.setMonitorChainEnabled(input: 2, enabled: true),
        EngineResult.ok,
      );
      expect(repo.state.fxHeld, isEmpty);
      expect(engine.monitorFxChainEnabled[2], isTrue);
      expect(engine.monitorFxChainEnabled[3], isTrue);
    });

    test(
      'a session whose effects do not fit with a linked pair loads everything '
      'and holds both sides together',
      () async {
        start();
        SessionRigMonitor monitor(int input, List<TrackEffect> effects) =>
            SessionRigMonitor(
              input: input,
              mode: MonitorMode.off,
              outputMask: 3,
              volume: 1,
              muted: false,
              effects: effects,
            );
        await repo.applySession(
          SessionRig(
            monitors: [
              monitor(0, _big()),
              monitor(2, _big()),
              monitor(3, [_fx(_reverb)]),
            ],
          ),
          consoleInputs: InputSetup().withPair(2, paired: true),
        );
        expect(repo.inputSetup.pairs.keys, [2]);
        expectBothHeld(2);
        expect(chainOn(0), isTrue);
        expect(repo.monitorEffects(3).single, _isType(_reverb));
        for (final input in [0, 2, 3]) {
          expect(repo.monitorMode(input), MonitorMode.off);
        }
      },
    );
  });

  test('what sounds on each input is told apart from what is saved', () {
    start();
    repo
      ..setMonitorEffects(input: 0, effects: [_fx(_drive)])
      ..setMonitorEffects(input: 2, effects: [_fx(_echo)])
      ..setMonitorEffects(input: 3, effects: [_fx(_reverb)]);
    link(0);
    link(2);
    final heard = repo.monitorsAsHeard();
    expect(heard[1]!.effects.single, _isType(_drive));
    expect(heard[3]!.effects.single, _isType(_echo));
    expect(repo.allMonitors()[3]!.effects.single, _isType(_reverb));
    expect(repo.inputChainRests(3), isTrue);
    unlink(2);
    expect(repo.monitorsAsHeard()[3]!.effects.single, _isType(_reverb));
    expect(repo.inputChainRests(3), isFalse);
  });

  test(
    'a session loaded without the pair gives each input its own chain',
    () async {
      start();
      repo.setMonitorEffects(input: 0, effects: [_fx(_drive)]);
      link(0);
      await repo.applySession(
        SessionRig(
          monitors: [
            SessionRigMonitor(
              input: 1,
              mode: MonitorMode.off,
              outputMask: 3,
              volume: 1,
              muted: false,
              effects: [_fx(_echo)],
            ),
          ],
        ),
        consoleInputs: const InputSetup.empty(),
      );
      expect(repo.inputSetup.pairs, isEmpty);
      expect(running(0), isEmpty);
      expect(running(1), [le.TrackEffectType.delay]);
      expect(repo.fxRecipesSettled, isTrue);
    },
  );
}

Matcher _isType(TrackEffectType type) =>
    isA<BuiltInEffect>().having((fx) => fx.type, 'type', type);
