import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_availability.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/owned_value_control.dart';
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, TrackSnapshot;

import '../../helpers/fake_audio_engine.dart';

BuiltInEffect _drive(String slotId) => BuiltInEffect(
  type: TrackEffectType.drive,
  slotId: slotId,
  params: const [0.3, 0.5, 0.5, 0.5],
);

/// A Drum Rack Reverb on its sixth ER room of 15, position 9 of the kind's
/// 19: a rack variant whose shown range is narrower than its kind's.
BuiltInEffect _reverb(String slotId) => fxModuleEntry(
  kFxModules.firstWhere((module) => module.name == 'Reverb'),
  const FxPreset(
    family: 'Drum Rack',
    name: 'p',
    id: 'p',
    type: 0,
    params: {'Rev ER': 5 / 14},
  ),
).copyWith(slotId: slotId);

void main() {
  late FakeAudioEngine engine;
  late LooperRepository looper;

  setUp(() {
    engine = FakeAudioEngine()
      ..nextSnapshot = const EngineSnapshot.initial().copyWith(
        tracks: List.generate(8, (_) => const TrackSnapshot.empty()),
        // Four inputs: 0 and 1 a pair, 2 mono, 3 excluded.
        inputChannels: 4,
        excludedInputMask: 1 << 3,
        outputChannels: 4,
        outputBusCount: 2,
      );
    looper = LooperRepository(
      engine: engine,
      ticker: const Stream<void>.empty(),
    )..startEngine(const EngineConfig());
    addTearDown(looper.dispose);
    expect(looper.setInputPair(input: 0, paired: true).isOk, isTrue);
    expect(looper.setLaneCount(channel: 1, count: 2).isOk, isTrue);
    for (final result in [
      looper.setMonitorEffects(input: 2, effects: [_drive('in-2')]),
      looper.setLaneEffects(channel: 1, lane: 1, effects: [_drive('ln-1')]),
      looper.setTrackEffects(channel: 0, effects: [_reverb('reverb')]),
      looper.setAllTracksEffects(effects: [_drive('all')]),
      looper.setOutputEffects(bus: 1, effects: [_drive('out-1')]),
    ]) {
      expect(result.isOk, isTrue);
    }
    expect(looper.setMasterGain(0.6).isOk, isTrue);
  });

  /// Every address the rig could be asked about: each stage at each index it
  /// has and one past, with and without a lane.
  final addresses = [
    for (final stage in FxStage.values)
      for (var index = -1; index < 9; index++) ...[
        FxAddress(stage: stage, index: index),
        for (var lane = 0; lane < 3; lane++)
          FxAddress(stage: stage, index: index, lane: lane),
      ],
  ];

  /// Every Mixer control the rig could be asked about, present or not.
  final mixTargets = <MixValueTarget>[
    for (var channel = -1; channel < 9; channel++) ...[
      TrackVolumeTarget(channel),
      TrackPanTarget(channel),
      for (var lane = -1; lane < 3; lane++) LaneVolumeTarget(channel, lane),
    ],
    for (var input = -1; input < 5; input++) ...[
      MonitorVolumeTarget(input),
      InputPanTarget(input),
      PairBalanceTarget(input),
    ],
    for (var bus = -1; bus < 3; bus++) ...[
      OutputLevelTarget(bus),
      OutputBalanceTarget(bus),
    ],
  ];

  test('every chain answers as the looper does', () {
    final rig = readControlRig(looper);
    for (final address in addresses) {
      expect(
        rig.chainEntriesAt(address),
        looper.chainEntriesAt(address),
        reason: '$address',
      );
    }
    expect(
      rig.chainEntriesAt(const FxAddress(stage: FxStage.input, index: 2)),
      isNotNull,
    );
    expect(
      rig.chainEntriesAt(const FxAddress(stage: FxStage.loop, index: 1)),
      isNull,
      reason: 'a Loop address names a chain only with its lane',
    );
  });

  test('the rig and the looper read every target the same', () {
    final rig = readControlRig(looper);
    final live = LooperRigReads(looper);
    final targets = <ControlValueTarget>[
      ...looper.availableFxParamTargets(),
      // Gone: a slot the rig does not have, and a parameter past the list.
      const FxParamTarget(
        address: FxAddress(stage: FxStage.track),
        slotId: 'gone',
        param: 0,
      ),
      const FxParamTarget(
        address: FxAddress(stage: FxStage.track),
        slotId: 'reverb',
        param: 99,
      ),
      ...mixTargets,
      const MasterGainTarget(),
    ];
    for (final target in targets) {
      expect(
        rig.valueResolves(target),
        live.valueResolves(target),
        reason: '$target',
      );
    }
    expect(rig.mixTargets, looper.availableMixValueTargets());
    for (final target in [
      ...looper.availableBindingTargets(),
      const FxChainTarget(FxAddress(stage: FxStage.output, index: 2)),
      const FxSlotTarget(
        address: FxAddress(stage: FxStage.input),
        slotId: 'x',
      ),
      const FxRackTarget(
        address: FxAddress(stage: FxStage.track),
        rackId: 'x',
      ),
    ]) {
      expect(
        rig.bindingResolves(target),
        looper.bindingEnabled(target) != null,
        reason: '$target',
      );
    }
  });

  test(
    'a Mixer control exists only where its track, input, pair or bus is',
    () {
      final rig = readControlRig(looper);
      expect(rig.valueResolves(const PairBalanceTarget(0)), isTrue);
      expect(rig.valueResolves(const InputPanTarget(0)), isFalse);
      expect(rig.valueResolves(const InputPanTarget(1)), isFalse);
      expect(rig.valueResolves(const InputPanTarget(2)), isTrue);
      expect(rig.valueResolves(const MonitorVolumeTarget(3)), isFalse);
      expect(rig.valueResolves(const LaneVolumeTarget(1, 1)), isTrue);
      expect(rig.valueResolves(const LaneVolumeTarget(1, 2)), isFalse);
      expect(rig.valueResolves(const OutputLevelTarget(1)), isTrue);
      expect(rig.valueResolves(const OutputLevelTarget(2)), isFalse);
    },
  );

  test("an instrument's level and pan exist only while it does (#1197)", () {
    const level = InstrumentLevelTarget('keys-1');
    const pan = InstrumentPanTarget('keys-1');
    expect(readControlRig(looper).valueResolves(level), isFalse);
    looper.setInstrumentSources(const [
      LiveSource.instrument(
        slot: 0,
        instrument: 'keys-1',
        name: 'Electric keys',
      ),
    ]);
    expect(
      looper.setMonitorVolume(input: kInstrumentSourceBase, volume: .75),
      EngineResult.ok,
    );
    var rig = readControlRig(looper);
    expect(rig.valueResolves(level), isTrue);
    expect(rig.valueResolves(pan), isTrue);
    expect(rig.instrumentNames, {'keys-1': 'Electric keys'});
    expect(LooperRigReads(looper).value(level), .75);
    // Removed, and a new instrument of the same sound in the same slot: the
    // old binding stays unavailable rather than driving the new one.
    looper.setInstrumentSources(const [
      LiveSource.instrument(
        slot: 0,
        instrument: 'keys-2',
        name: 'Electric keys',
      ),
    ]);
    rig = readControlRig(looper);
    expect(rig.valueResolves(level), isFalse);
    expect(rig.valueResolves(pan), isFalse);
    expect(LooperRigReads(looper).value(level), isNull);
    expect(rig.valueResolves(const InstrumentLevelTarget('keys-2')), isTrue);
    // The slot's index form is never offered for an instrument.
    expect(
      rig.valueResolves(const MonitorVolumeTarget(kInstrumentSourceBase)),
      isFalse,
    );
  });

  test("the live reads give a parameter in its rack's range, a Mixer value "
      'and the master gain', () {
    final live = LooperRigReads(looper);
    const room = FxParamTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'reverb',
      param: 2,
    );
    expect(live.value(room), closeTo(5 / 14, 1e-9));
    expect(
      live.value(
        const FxParamTarget(
          address: FxAddress(stage: FxStage.track),
          slotId: 'reverb',
          param: 99,
        ),
      ),
      isNull,
    );
    expect(live.value(const MasterGainTarget()), 0.6);
    expect(live.value(const TrackVolumeTarget(0)), isNotNull);
    expect(live.value(const TrackVolumeTarget(8)), isNull);
    expect(live.value(const ClickVolumeTarget()), isNull);
    expect(
      (looper.trackEffects(0).single as BuiltInEffect).params[2],
      closeTo(9 / 18, 1e-9),
    );
  });

  test('the targets on offer keep the looper order, owned values before the '
      'master', () {
    const owned = OwnedValueSnapshots(clickVolume: 0.5);
    final targets = ControlAvailability(
      rig: readControlRig(looper),
      owned: owned,
    ).targets;
    expect(targets, [
      ...looper.availableFxParamTargets(),
      ...looper.availableMixValueTargets(),
      ...ownedValueTargets.where(owned.resolves),
      const MasterGainTarget(),
    ]);
    expect(targets, contains(const ClickVolumeTarget()));
    // In signal order: the input chain, then the lane, the track, every
    // track and the output.
    expect(
      targets.whereType<FxParamTarget>().map((t) => t.slotId).toSet().toList(),
      ['in-2', 'ln-1', 'reverb', 'all', 'out-1'],
    );
  });
}
