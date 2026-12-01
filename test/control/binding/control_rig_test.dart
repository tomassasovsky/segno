import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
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
    params: const [0.3, 0.5, 0.5, 0.5],
  );
  // A Studio Rack Pitch Shift: the octaver's -24..+24 semitones, shown as
  // the rack's -12..+12 (#1442). The preset's +6 is 0.75 of the rack's range
  // and 0.625 of the kind's.
  final pitch = fxModuleEntry(
    kFxModules.firstWhere((module) => module.name == 'Pitch shift'),
    const FxPreset(
      family: 'Studio Rack',
      name: 'p',
      id: 'p',
      type: 0,
      params: {'Pitch': 1, 'Pitch Shift': 0.75, 'Pitch Mix': 1},
    ),
  ).copyWith(slotId: 'pitch');
  final rig = ControlRig(
    chains: {
      track: [drive, pitch],
      lane: const [],
    },
    mixValues: {const TrackVolumeTarget(0): 0.4},
    masterGain: 0.7,
  );

  group('ControlRig', () {
    test('answers a chain address as the looper does', () {
      expect(rig.chainEntriesAt(track), [drive, pitch]);
      expect(
        rig.chainEntriesAt(const FxAddress(stage: FxStage.track, lane: 2)),
        [drive, pitch],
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
      expect(rig.value(param), closeTo(0.3, 1e-9));
      const shift = FxParamTarget(address: track, slotId: 'pitch', param: 0);
      expect(pitch.params[0], closeTo(0.625, 1e-9));
      expect(rig.value(shift), closeTo(0.75, 1e-9));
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
