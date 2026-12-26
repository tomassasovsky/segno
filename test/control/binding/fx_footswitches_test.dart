import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_binding_set.dart';

void main() {
  group('FxFootswitches', () {
    const address = FxAddress(stage: FxStage.track);
    const drive = FxSlotTarget(address: address, slotId: 'drive');
    const reverb = FxSlotTarget(address: address, slotId: 'reverb');
    final first = ConsoleFootswitch.all.first;
    final second = ConsoleFootswitch.all[1];
    const jack = JackFootswitch(PedalCtrlJack.ctrl1, 0);

    FxFootswitches pressAndHold(FxSlotTarget press, FxSlotTarget hold) =>
        FxFootswitches(
          PedalBindingSet([
            PedalBinding(
              key: first.key,
              target: press.canonicalString(),
              holdTarget: hold.canonicalString(),
            ),
          ]),
          ExternalPedalSetup(),
        );

    FxFootswitches whileHeld(FxSlotTarget target) => FxFootswitches(
      PedalBindingSet([
        PedalBinding(
          key: first.key,
          target: target.canonicalString(),
          behavior: BindingBehavior.momentary,
        ),
      ]),
      ExternalPedalSetup(),
    );

    test('one that turns the pedal already stays as it is', () {
      for (final now in [pressAndHold(drive, reverb), whileHeld(drive)]) {
        expect(now.moved(drive, first), now);
      }
    });

    test('one given another pedal keeps its hold', () {
      final now = pressAndHold(reverb, reverb).moved(drive, first);
      final binding = now.bindings.bindings.single;
      expect(binding.decodeTarget(), drive);
      expect(binding.decodeHoldTarget(), reverb);
      final held = whileHeld(reverb).moved(drive, first);
      expect(held.bindings.bindings.single.behavior, BindingBehavior.toggle);
    });

    test('one that held the pedal presses it instead', () {
      final now = pressAndHold(reverb, drive).moved(drive, first);
      final binding = now.bindings.bindings.single;
      expect(binding.decodeTarget(), drive);
      expect(binding.decodeHoldTarget(), isNull);
    });

    test('going back returns what each did before', () {
      final before = pressAndHold(drive, reverb);
      for (final to in [second, jack, null]) {
        final after = before.moved(drive, to);
        expect(after.of(drive), [?to]);
        expect(after.movedBack(before, drive, to).bindings, before.bindings);
        expect(after.movedBack(before, drive, to).of(drive), [first]);
      }
    });

    test('a button on a jack keeps when it turns the pedal', () {
      final held = FxFootswitches(
        PedalBindingSet.empty,
        ExternalPedalSetup(),
      ).moved(drive, jack);
      final button = held.external.forJack(jack.jack);
      final row = button.single.controls.activations.single;
      final now = FxFootswitches(
        held.bindings,
        held.external.withJack(
          jack.jack,
          button.withSwitch(
            0,
            button.single.copyWith(
              controls: ExternalControls(
                activations: [row.withCondition(ExternalCondition.held)],
              ),
            ),
          ),
        ),
      );
      expect(now.moved(drive, jack), now);
    });
  });
}
