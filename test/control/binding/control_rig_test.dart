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
  // A Dub Rack Parametric EQ: its one bell is the high-mid band's rows 7..9,
  // and the low-mid band's rows 4..6 are fixed.
  final para = fxModuleEntry(
    kFxModules.firstWhere((module) => module.name == 'Parametric EQ'),
    const FxPreset(
      family: 'Dub Rack',
      name: 'p',
      id: 'p',
      type: 0,
      params: {'Para EQ': 1, 'EQ Mid Gain': 0.7},
    ),
  ).copyWith(slotId: 'para');
  final rig = ControlRig(
    chains: {
      track: [drive, pitch, para],
      lane: const [],
    },
    mixTargets: const [TrackVolumeTarget(0)],
  );

  group('ControlRig', () {
    test('answers a chain address as the looper does', () {
      expect(rig.chainEntriesAt(track), [drive, pitch, para]);
      expect(
        rig.chainEntriesAt(const FxAddress(stage: FxStage.track, lane: 2)),
        [drive, pitch, para],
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

    test('resolves a parameter, a Mixer control and the master gain', () {
      expect(
        rig.valueResolves(
          const FxParamTarget(address: track, slotId: 'd-1', param: 0),
        ),
        isTrue,
      );
      expect(
        rig.valueResolves(
          const FxParamTarget(address: track, slotId: 'pitch', param: 0),
        ),
        isTrue,
      );
      expect(
        rig.valueResolves(
          const FxParamTarget(address: track, slotId: 'd-1', param: 99),
        ),
        isFalse,
      );
      expect(rig.valueResolves(const TrackVolumeTarget(0)), isTrue);
      expect(rig.valueResolves(const TrackVolumeTarget(1)), isFalse);
      expect(rig.valueResolves(const MasterGainTarget()), isTrue);
      expect(
        rig.valueResolves(const ClickVolumeTarget()),
        isFalse,
        reason: "an owned value is its owner's to answer",
      );
    });

    test('treats a parameter its rack variant hides as gone', () {
      // A binding saved on the bell before it moved to rows 7..9 names row
      // 4: the pedal would move a band nobody sees, so it is stale.
      for (final param in [4, 5, 6]) {
        expect(
          rig.valueResolves(
            FxParamTarget(address: track, slotId: 'para', param: param),
          ),
          isFalse,
          reason: 'row $param is fixed',
        );
      }
      for (final param in [7, 8, 9]) {
        expect(
          rig.valueResolves(
            FxParamTarget(address: track, slotId: 'para', param: param),
          ),
          isTrue,
          reason: 'row $param is the bell',
        );
      }
    });
  });
}
