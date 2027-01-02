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

    test('those of a pedal turn another in the same way, and no other '
        'does', () {
      const echo = FxSlotTarget(address: address, slotId: 'echo');
      final console = pressAndHold(reverb, drive).repointed(drive, echo);
      final binding = console.bindings.bindings.single;
      expect(binding.decodeTarget(), reverb);
      expect(binding.decodeHoldTarget(), echo);
      expect(
        whileHeld(drive)
            .repointed(drive, echo)
            .bindings
            .bindings
            .single
            .behavior,
        BindingBehavior.momentary,
      );

      final button = ExternalSwitchSetup(
        controls: ExternalControls(
          activations: const [
            ExternalActivation(
              target: drive,
              condition: ExternalCondition.held,
            ),
            ExternalActivation(target: reverb),
          ],
        ),
      );
      final plugged = FxFootswitches(
        PedalBindingSet.empty,
        ExternalPedalSetup().withJack(
          PedalCtrlJack.ctrl1,
          ExternalJackSetup.empty.withSwitch(0, button),
        ),
      );
      final next = plugged.repointed(drive, echo);
      expect(next.turnedBy(jack), [echo, reverb]);
      expect(next.repointed(echo, drive), plugged);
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

    group('a whole track', () {
      const track = FxChainTarget(address);
      final untouched = FxFootswitches(
        PedalBindingSet.empty,
        ExternalPedalSetup(),
      );

      test('is turned by its own footswitch until something is put on it', () {
        expect(untouched.of(track), [first]);
        expect(untouched.isAsItCame(first), isTrue);
        final given = untouched.moved(drive, first);
        expect(given.of(track), isEmpty);
        expect(given.isAsItCame(first), isFalse);
      });

      test('its own goes on beside another, and alone once picked again', () {
        final both = untouched.moved(track, second);
        expect(both.of(track), [first, second]);
        expect(both.moved(track, first), untouched);
        expect(untouched.moved(track, first), untouched);
      });

      test('its own given back to it is as it came, or keeps its hold', () {
        expect(untouched.moved(drive, first).moved(track, first), untouched);
        final held = pressAndHold(drive, reverb).moved(track, first);
        expect(held.of(track), [first]);
        expect(held.of(reverb), [first]);
      });

      test('going back returns what each did before', () {
        final before = untouched.moved(drive, second);
        final after = before.moved(track, second);
        expect(after.movedBack(before, track, second), before);
      });
    });

    test('Clear turns nothing until something is put on it', () {
      expect(
        FxFootswitches(
          PedalBindingSet.empty,
          ExternalPedalSetup(),
        ).turnedBy(ConsoleFootswitch.all.last),
        isEmpty,
      );
    });
  });
}
