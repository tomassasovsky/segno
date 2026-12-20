import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/cubit/control_cubit.dart';

/// How a built-in pedal's FX mode controls read: lit as its LED is, or
/// stale when the rig no longer has the first control, the one the face
/// names (R25).
typedef FxSwitchReading = ({bool lit, bool stale});

/// Why a refused FX-mode stomp changed nothing.
enum FootFxRefusal {
  /// The rig has none of what the pedal controls.
  unavailable,

  /// The rig refused the write.
  failed,
}

/// What one switch does on the FX face (pen 10/03, #1229).
enum FootFxRole {
  /// Runs its Controls list for the current bank (SEG-197).
  controls,

  /// Switches bank (its Hold arms performance recording).
  bank,

  /// Back to the mode FX was entered from.
  exit,

  /// Controls nothing in FX mode: its list is empty.
  inert,
}

/// One switch on the FX face.
class FootFxPedal extends Equatable {
  /// Creates one switch's projection.
  const new({
    required this.button,
    required this.role,
    this.control,
    this.more = 0,
    this.entries,
    this.momentary = false,
    this.lit = false,
    this.stale = false,
    this.available = true,
  });

  /// The physical switch.
  final PedalButton button;

  /// What it does.
  final FootFxRole role;

  /// The target of the first control in the pedal's list, the one the face
  /// names: an [FxBindingTarget] or a [ControlValueTarget]. Null unless the
  /// role is [FootFxRole.controls].
  final Object? control;

  /// How many more controls the list has after [control] (O6).
  final int more;

  /// The chain [control] is in, in signal order, or null when that chain
  /// does not exist or [control] is not an effect. The face names the pedal
  /// from it.
  final List<TrackEffect>? entries;

  /// Whether the list has only Held and Released rows: the pedal acts while
  /// it is down, and is lit only then.
  final bool momentary;

  /// Whether its LED is lit; the face's selection bar mirrors it.
  final bool lit;

  /// A list whose first control the rig no longer has: it stays pressable
  /// and is refused with a notice when the rig has none of the list.
  final bool stale;

  /// Whether the switch can act at all. False only when there is nothing
  /// behind it.
  final bool available;

  @override
  List<Object?> get props => [
    button,
    role,
    control,
    more,
    entries,
    momentary,
    lit,
    stale,
    available,
  ];
}

/// Every switch of the FX face. Equatable, so the face rebuilds only when
/// what it draws changes, not on every meter tick.
class FootFxProjection extends Equatable {
  /// Creates a complete projection.
  const new(this.pedals);

  /// All ten switches.
  final Map<PedalButton, FootFxPedal> pedals;

  /// The read of [button].
  FootFxPedal operator [](PedalButton button) => pedals[button]!;

  @override
  List<Object?> get props => [pedals];
}

/// Reads one FX chain's entries, or null when the chain does not exist.
typedef FxChainLookup = List<TrackEffect>? Function(FxAddress address);

/// Projects every switch of the FX face from Control's state.
///
/// A pedal reads [ControlState.fxSwitches], the same values the LEDs
/// project, so the face and the plate cannot disagree. Pure. [chainAt]
/// reads the chain a pedal's first control is in (`LooperRepository`'s
/// `chainEntriesAt`), so the face can name it.
FootFxProjection projectFootFx(
  ControlState control, {
  required FxChainLookup chainAt,
}) => FootFxProjection(
  Map.unmodifiable({
    for (final button in PedalButton.values)
      button: _project(control, button, chainAt),
  }),
);

FootFxPedal _project(
  ControlState control,
  PedalButton button,
  FxChainLookup chainAt,
) {
  switch (button) {
    case PedalButton.mode:
      return FootFxPedal(button: button, role: FootFxRole.exit, lit: true);
    case PedalButton.bank:
      return FootFxPedal(
        button: button,
        role: FootFxRole.bank,
        lit: control.activeBank == 1,
      );
    case PedalButton.recPlay ||
        PedalButton.stop ||
        PedalButton.undo ||
        PedalButton.clear ||
        PedalButton.track1 ||
        PedalButton.track2 ||
        PedalButton.track3 ||
        PedalButton.track4:
      break;
  }
  final controls = control.pedalSetup.fxControlsFor(
    button,
    bank: control.activeBank,
  );
  if (controls.isEmpty) {
    return FootFxPedal(
      button: button,
      role: FootFxRole.inert,
      available: false,
    );
  }
  final Object first = controls.activations.isNotEmpty
      ? controls.activations.first.target
      : controls.parameters.first.target;
  final address = switch (first) {
    FxBindingTarget(:final address) => address,
    FxParamTarget(:final address) => address,
    _ => null,
  };
  final reading = control.fxSwitches[button];
  return FootFxPedal(
    button: button,
    role: FootFxRole.controls,
    control: first,
    more: controls.activations.length + controls.parameters.length - 1,
    entries: address == null ? null : chainAt(address),
    momentary:
        controls.activations.every((row) => row.condition.readsContact) &&
        controls.parameters.every(
          (row) => row.condition == ExternalValueCondition.heldReleased,
        ),
    lit: reading?.lit ?? false,
    stale: reading?.stale ?? false,
  );
}
