import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_binding_set.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';

/// A switch under the foot that can turn an effect on and off.
sealed class FxFootswitch extends Equatable {
  const new();
}

/// A footswitch of the console, in FX mode.
final class ConsoleFootswitch extends FxFootswitch {
  /// Creates the footswitch [key] names.
  const new(this.key);

  /// The switch, and its bank.
  final PedalBindingKey key;

  /// Every one that can turn an effect on and off: the tracks', in order,
  /// then Clear.
  static final List<ConsoleFootswitch> all = List.unmodifiable([
    for (var bank = 0; bank < PedalBindingKey.bankCount; bank++)
      for (final button in kTrackSwitches)
        ConsoleFootswitch(PedalBindingKey(button: button, bank: bank)),
    const ConsoleFootswitch(PedalBindingKey(button: PedalButton.clear)),
  ]);

  @override
  List<Object?> get props => [key];
}

/// A button of a footswitch plugged into a CTRL jack.
final class JackFootswitch extends FxFootswitch {
  /// Creates button [index] of the footswitch on [jack].
  const new(this.jack, this.index);

  /// The jack.
  final PedalCtrlJack jack;

  /// Which of its buttons, from 0.
  final int index;

  @override
  List<Object?> get props => [jack, index];
}

/// What every footswitch turns on and off.
class FxFootswitches extends Equatable {
  /// Reads the console's [bindings] and the [external] pedals'.
  const new(this.bindings, this.external);

  /// The console's own.
  final PedalBindingSet bindings;

  /// The CTRL jacks'.
  final ExternalPedalSetup external;

  PedalBinding? _binding(PedalBindingKey key) =>
      bindings.lookup(key.button, bank: key.bank ?? 0);

  /// What was put on [on], or null when it is as it came.
  PedalBinding? putOn(ConsoleFootswitch on) => _binding(on.key);

  ExternalSwitchSetup? _button(JackFootswitch on) =>
      external.forJack(on.jack).switchAt(on.index);

  ExternalActivation? _row(JackFootswitch on, FxBindingTarget target) =>
      _button(on)?.controls.activations
          .where((row) => row.target == target)
          .firstOrNull;

  /// The buttons of the footswitch [jack] is set up for: none for an
  /// expression pedal.
  List<JackFootswitch> onJack(PedalCtrlJack jack) => [
    for (var i = 0; i < external.forJack(jack).type.switchCount; i++)
      JackFootswitch(jack, i),
  ];

  /// What the footswitch [key] turns with nothing put on it: the effects of
  /// its own track, or nothing for Clear.
  static FxBindingTarget? _own(PedalBindingKey key) =>
      switch (pedalTrackChannel(key.button, key.bank ?? 0)) {
        null => null,
        final channel => FxChainTarget(
          FxAddress(stage: FxStage.track, index: channel),
        ),
      };

  /// Whether nothing is put on [on], so that it turns its own track.
  bool isAsItCame(FxFootswitch on) =>
      on is ConsoleFootswitch && _binding(on.key) == null;

  /// What a press of [on] turns on and off.
  List<FxBindingTarget> turnedBy(FxFootswitch on) => switch (on) {
    ConsoleFootswitch(:final key) => [
      ?switch (_binding(key)) {
        null => _own(key),
        final binding => binding.decodeTarget(),
      },
    ],
    JackFootswitch() => [
      for (final row
          in _button(on)?.controls.activations ?? const <ExternalActivation>[])
        row.target,
    ],
  };

  /// What [on] turns on and off, by a press or a hold.
  List<FxBindingTarget> reachedBy(FxFootswitch on) => [
    ...turnedBy(on),
    if (on is ConsoleFootswitch) ?_binding(on.key)?.decodeHoldTarget(),
  ];

  /// Every footswitch: the console's, then those the CTRL jacks are set up
  /// for.
  List<FxFootswitch> get all => [
    ...ConsoleFootswitch.all,
    for (final jack in PedalCtrlJack.values) ...onJack(jack),
  ];

  /// The footswitches that turn [target] on and off, by a press or a hold.
  List<FxFootswitch> of(FxBindingTarget target) => [
    for (final on in all)
      if (reachedBy(on).contains(target)) on,
  ];

  /// Has [to] alone turn [target] on and off, or nothing. A footswitch of the
  /// console leaves what its press did before and keeps its hold; a button on
  /// a jack can do both. One that turns it already stays as it is.
  ///
  /// A track's own footswitch goes on turning the track while nothing else is
  /// put on it.
  FxFootswitches moved(FxBindingTarget target, FxFootswitch? to) {
    var next = bindings.withoutTargets((each) => each == target);
    if (to case ConsoleFootswitch(:final key)) {
      final encoded = target.canonicalString();
      final was = _binding(key);
      final own = _own(key) == target;
      next = switch (was) {
        null when own => next,
        null => next.withBinding(PedalBinding(key: key, target: encoded)),
        final was when was.decodeTarget() == target => next.withBinding(was),
        final was when own && !was.hasHold => next.without(key),
        final was => next.withBinding(
          was.copyWith(
            target: encoded,
            behavior: BindingBehavior.toggle,
            scope: BindingScope.fixed,
            clearHold: was.decodeHoldTarget() == target,
          ),
        ),
      };
    }
    var jacks = external;
    for (final jack in PedalCtrlJack.values) {
      for (final on in onJack(jack)) {
        jacks = _with(
          jacks,
          on,
          target,
          on == to
              ? _row(on, target) ?? ExternalActivation(target: target)
              : null,
        );
      }
    }
    return FxFootswitches(next, jacks);
  }

  /// Takes back what [moved] did to [before], and nothing done since to any
  /// other footswitch.
  FxFootswitches movedBack(
    FxFootswitches before,
    FxBindingTarget target,
    FxFootswitch? to,
  ) {
    var next = bindings;
    var jacks = external;
    for (final on in {...before.of(target), ?to}) {
      switch (on) {
        case ConsoleFootswitch(:final key):
          final was = before._binding(key);
          next = was == null ? next.without(key) : next.withBinding(was);
        case JackFootswitch():
          jacks = _with(jacks, on, target, before._row(on, target));
      }
    }
    return FxFootswitches(next, jacks);
  }

  /// Has every footswitch that turns [from] turn [to] instead, in the same way.
  FxFootswitches repointed(FxBindingTarget from, FxBindingTarget to) {
    var jacks = external;
    for (final on in of(from).whereType<JackFootswitch>()) {
      final jack = jacks.forJack(on.jack);
      final button = jack.switchAt(on.index)!;
      jacks = jacks.withJack(
        on.jack,
        jack.withSwitch(
          on.index,
          button.copyWith(
            controls: button.controls.repointActivation(from, to),
          ),
        ),
      );
    }
    return FxFootswitches(bindings.repointed(from, to), jacks);
  }

  static ExternalPedalSetup _with(
    ExternalPedalSetup setup,
    JackFootswitch on,
    FxBindingTarget target,
    ExternalActivation? row,
  ) {
    final jack = setup.forJack(on.jack);
    final button = jack.switchAt(on.index);
    if (button == null) return setup;
    return setup.withJack(
      on.jack,
      jack.withSwitch(
        on.index,
        button.copyWith(
          controls: row == null
              ? button.controls.withoutActivation(target)
              : button.controls.withActivation(row),
        ),
      ),
    );
  }

  @override
  List<Object?> get props => [bindings, external];
}
