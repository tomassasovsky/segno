import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_labels.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

BuiltInEffect _drive(String slotId) =>
    BuiltInEffect(type: TrackEffectType.drive, slotId: slotId);

void main() {
  /// A rig whose tracks are NAMED — the point of #526. Track 3 has no name of
  /// its own, so it still falls back to the ordinal, which is how a partly
  /// named rig reads.
  const names = ['drums', 'bass', 'rhythm', 'TRACK 4'];

  late AppLocalizations l10n;
  late _MockLooperRepository looper;

  /// The rig as ControlCubit reads it from [looper] now.
  ControlRig rig() => readControlRig(looper);
  late Map<int, List<TrackEffect>> trackChains;
  late Map<(int, int), List<TrackEffect>> laneChains;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    looper = _MockLooperRepository();
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.laneCount(any())).thenReturn(1);
    trackChains = {
      3: [
        _drive('t-1'),
        const PluginEffect(
          ref: PluginRef(format: PluginFormat.vst3, id: 'p'),
          slotId: 'plug-1',
        ),
      ],
    };
    laneChains = {
      (1, 0): [_drive('l-1')],
    };
    when(looper.allMonitors).thenReturn(const {});
    when(looper.allLaneChains).thenAnswer(
      (_) => {for (final key in laneChains.keys) key: const FxChainEnvelope()},
    );
    when(looper.allTrackChains).thenAnswer(
      (_) => {
        for (final channel in trackChains.keys)
          channel: const FxChainEnvelope(),
      },
    );
    when(() => looper.monitorEffects(any())).thenReturn(const []);
    when(() => looper.laneEffects(any(), any())).thenAnswer(
      (i) =>
          laneChains[(
            i.positionalArguments[0] as int,
            i.positionalArguments[1] as int,
          )] ??
          const [],
    );
    when(() => looper.trackEffects(any()))
        .thenAnswer((i) => trackChains[i.positionalArguments[0]] ?? const []);
    when(() => looper.outputEffects(0)).thenReturn(const []);
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.outputChainEnabled(any())).thenReturn(true);
    when(() => looper.allTracksChainEnabled).thenReturn(true);
    when(() => looper.state).thenReturn(const LooperState(outputBusCount: 1));
  });

  group('fxStageLabel', () {
    test('names every stage', () {
      expect(
        fxStageLabel(
          l10n,
          names,
          const FxAddress(stage: FxStage.input, index: 2),
        ),
        l10n.pedalAssignStageInput(3),
      );
      expect(
        fxStageLabel(
          l10n,
          names,
          const FxAddress(stage: FxStage.loop, index: 1, lane: 0),
        ),
        'bass lane 1',
      );
      expect(
        fxStageLabel(
          l10n,
          names,
          const FxAddress(stage: FxStage.track, index: 3),
        ),
        l10n.pedalAssignStageTrack('TRACK 4'),
      );
      expect(
        fxStageLabel(l10n, names, const FxAddress(stage: FxStage.output)),
        l10n.pedalAssignStageOutput(1),
      );
    });
  });

  group('bindingTargetLabel', () {
    test('names a chain by its stage and a slot by its stable id', () {
      const address = FxAddress(stage: FxStage.track, index: 3);

      expect(
        bindingTargetLabel(l10n, names, const FxChainTarget(address)),
        l10n.pedalAssignChainTarget(l10n.pedalAssignStageTrack('TRACK 4')),
      );
      expect(
        bindingTargetLabel(
          l10n,
          names,
          const FxSlotTarget(address: address, slotId: 't-1'),
        ),
        contains('t-1'),
      );
    });
  });

  group('boundTargetLabel', () {
    const address = FxAddress(stage: FxStage.track, index: 3);
    const rack = FxRackTarget(address: address, rackId: 'rack-1');

    test('names a rack the rig still has by its own name', () {
      trackChains[3] = [
        BuiltInEffect(
          type: TrackEffectType.drive,
          slotId: 'r-a',
          rack: const FxRack(id: 'rack-1', name: 'Clean Rhythm', art: 'guitar'),
        ),
      ];
      expect(
        boundTargetLabel(l10n, names, rig(), rack),
        '${fxStageLabel(l10n, names, address)} · Clean Rhythm',
      );
    });

    test('names a rack that is gone as the bare label does', () {
      expect(
        boundTargetLabel(l10n, names, rig(), rack),
        bindingTargetLabel(l10n, names, rack),
      );
      expect(
        boundTargetLabel(l10n, names, rig(), rack),
        endsWith(l10n.externalActivationRack),
      );
    });

    test('names a chain or an effect as the bare label does', () {
      const chain = FxChainTarget(address);
      const slot = FxSlotTarget(address: address, slotId: 't-1');
      expect(
        boundTargetLabel(l10n, names, rig(), chain),
        bindingTargetLabel(l10n, names, chain),
      );
      expect(
        boundTargetLabel(l10n, names, rig(), slot),
        bindingTargetLabel(l10n, names, slot),
      );
    });
  });

  group('valueTargetLabel', () {
    test('names the rig-level controls', () {
      expect(
        valueTargetLabel(l10n, names, rig(), const TrackVolumeTarget(2)),
        l10n.midiLearnTargetVolume('rhythm'),
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const MasterGainTarget()),
        l10n.midiLearnTargetMaster,
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const ClickVolumeTarget()),
        l10n.clickVolumeLabel,
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const ClickModeValueTarget()),
        '${l10n.expressionDestinationLoopDefaults} · '
        '${l10n.loopTempoHearClick}',
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const CountInValueTarget()),
        '${l10n.expressionDestinationLoopDefaults} · '
        '${l10n.loopTempoCountIn}',
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const DefaultOneShotTarget()),
        '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopPlaybackLabel}',
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const TrackOneShotTarget(1)),
        '${l10n.trackName(names, 1)} · ${l10n.loopPlaybackLabel}',
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const DefaultRecordTimingTarget()),
        '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopTimingLabel}',
      );
      expect(
        valueTargetLabel(l10n, names, rig(), const TrackRecordTimingTarget(1)),
        '${l10n.trackName(names, 1)} · ${l10n.loopTimingLabel}',
      );
    });

    test('names every Mixer coordinate without using a mutable alias', () {
      const targets = <MixValueTarget>[
        TrackVolumeTarget(1),
        LaneVolumeTarget(1, 0),
        MonitorVolumeTarget(2),
        TrackPanTarget(1),
        InputPanTarget(2),
        PairBalanceTarget(2),
        OutputLevelTarget(0),
        OutputBalanceTarget(0),
      ];
      final labels = [
        for (final target in targets)
          valueTargetLabel(l10n, names, rig(), target),
      ];

      expect(labels, everyElement(isNotEmpty));
      expect(labels.toSet(), hasLength(targets.length));
      expect(labels[1], 'bass lane 1 · Volume');
      expect(labels[2], 'Input 3 · Volume');
      expect(labels[5], contains('4'));
      expect(labels[6], contains('1'));
    });

    test("names a live FX param with the effect type's own parameter name", () {
      const target = FxParamTarget(
        address: FxAddress(stage: FxStage.track, index: 3),
        slotId: 't-1',
        param: 1,
      );

      expect(
        valueTargetLabel(l10n, names, rig(), target),
        l10n.midiLearnTargetParam(
          l10n.pedalAssignStageTrack('TRACK 4'),
          't-1',
          l10n.paramLevel,
        ),
      );
    });

    test('falls back to the bare index when the slot is gone', () {
      // A stale row still has to say what it used to drive, so the label never
      // vanishes with the slot.
      const target = FxParamTarget(
        address: FxAddress(stage: FxStage.track, index: 3),
        slotId: 'gone',
        param: 2,
      );

      expect(valueTargetLabel(l10n, names, rig(), target), contains('#2'));
    });

    test('falls back for a plugin slot and an out-of-range param', () {
      const plugin = FxParamTarget(
        address: FxAddress(stage: FxStage.track, index: 3),
        slotId: 'plug-1',
        param: 0,
      );
      const past = FxParamTarget(
        address: FxAddress(stage: FxStage.track, index: 3),
        slotId: 't-1',
        param: 99,
      );

      expect(valueTargetLabel(l10n, names, rig(), plugin), contains('#0'));
      expect(valueTargetLabel(l10n, names, rig(), past), contains('#99'));
    });

    test('a lane-less Loop address names no parameter, like the resolver', () {
      // The resolvers refuse to coerce it onto lane 0 (A9); a label naming
      // lane 0's effect would describe a chain nothing ever writes to.
      const laneless = FxParamTarget(
        address: FxAddress(stage: FxStage.loop, index: 1),
        slotId: 'l-1',
        param: 0,
      );

      expect(valueTargetLabel(l10n, names, rig(), laneless), contains('#0'));
    });
  });

  group('fxSlotName', () {
    test('a rack pedal is named by its catalogue module, a single effect by '
        'its type (#1750)', () {
      trackChains[3] = [
        _drive('t-1'),
        BuiltInEffect(
          type: TrackEffectType.overdrive,
          slotId: 'lofi-1',
          module: 'Distortion',
          rack: const FxRack(id: 'r', name: 'Grubby', art: 'lo-fi'),
        ),
        const PluginEffect(
          ref: PluginRef(format: PluginFormat.vst3, id: 'p'),
          slotId: 'plug-1',
        ),
      ];
      const address = FxAddress(stage: FxStage.track, index: 3);

      expect(
        fxSlotName(
          l10n,
          rig(),
          const FxSlotTarget(address: address, slotId: 'lofi-1'),
        ),
        'Distortion',
      );
      expect(
        fxSlotName(
          l10n,
          rig(),
          const FxSlotTarget(address: address, slotId: 't-1'),
        ),
        l10n.effectTypeLabel(TrackEffectType.drive),
      );
      // A plugin with no name yet falls back as every surface does.
      expect(
        fxSlotName(
          l10n,
          rig(),
          const FxSlotTarget(address: address, slotId: 'plug-1'),
        ),
        'p',
      );
    });
  });
}
