import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

void main() {
  const track = FxAddress(stage: FxStage.track);
  const lane = FxAddress(stage: FxStage.loop, index: 1, lane: 0);
  const rack = FxRack(id: 'rack-1', name: 'Clean Rhythm', art: 'guitar');
  final drive = BuiltInEffect(
    type: TrackEffectType.drive,
    slotId: 'd-1',
    rack: rack,
  );
  final rig = ControlRig(
    chains: {
      track: [drive],
      lane: const [],
    },
    mixValues: {const TrackVolumeTarget(0): 0.4},
    masterGain: 0.7,
  );

  group('ControlRig', () {
    test('answers a chain address as the looper does', () {
      expect(rig.chainEntriesAt(track), [drive]);
      expect(
        rig.chainEntriesAt(const FxAddress(stage: FxStage.track, lane: 2)),
        [drive],
        reason: 'a stage other than Loop ignores a lane',
      );
      expect(rig.chainEntriesAt(lane), isEmpty);
      expect(
        rig.chainEntriesAt(const FxAddress(stage: FxStage.loop, index: 1)),
        isNull,
        reason: 'a Loop address needs its lane',
      );
      expect(
        rig.chainEntriesAt(const FxAddress(stage: FxStage.track, index: -1)),
        isNull,
      );
    });

    test('resolves a chain, an effect and a rack it has, and nothing else', () {
      expect(rig.bindingResolves(const FxChainTarget(track)), isTrue);
      expect(
        rig.bindingResolves(
          const FxChainTarget(FxAddress(stage: FxStage.output)),
        ),
        isFalse,
      );
      expect(
        rig.bindingResolves(const FxSlotTarget(address: track, slotId: 'd-1')),
        isTrue,
      );
      expect(
        rig.bindingResolves(const FxSlotTarget(address: track, slotId: 'x')),
        isFalse,
      );
      expect(
        rig.bindingResolves(
          const FxRackTarget(address: track, rackId: 'rack-1'),
        ),
        isTrue,
      );
      expect(rig.rackGroupAt(track, 'rack-1')?.rack, rack);
      expect(rig.rackGroupAt(track, 'gone'), isNull);
    });

    test('reads a parameter, a Mixer control and the master gain', () {
      const param = FxParamTarget(address: track, slotId: 'd-1', param: 0);
      expect(rig.valueResolves(param), isTrue);
      expect(rig.value(param), isNotNull);
      const past = FxParamTarget(address: track, slotId: 'd-1', param: 99);
      expect(rig.valueResolves(past), isFalse);
      expect(rig.value(past), isNull);
      expect(rig.value(const TrackVolumeTarget(0)), 0.4);
      expect(rig.valueResolves(const TrackVolumeTarget(1)), isFalse);
      expect(rig.value(const MasterGainTarget()), 0.7);
      expect(rig.valueResolves(const ClickVolumeTarget()), isFalse);
      expect(rig.value(const ClickVolumeTarget()), isNull);
    });
  });
}
