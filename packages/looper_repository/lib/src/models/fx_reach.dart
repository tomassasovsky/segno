import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/fx_address.dart';
import 'package:looper_repository/src/models/track_effect.dart';

/// One switch in the rig that a control can flip (#1711, #1723): a whole
/// chain's effects power, one rack's, or one effect's own.
final class FxSwitchKey extends Equatable {
  /// The effects power of the chain at [address].
  const new chain(this.address) : rackId = null, slotId = null;

  /// The switch of the rack [rackId] ([FxRack.id]) in the chain at
  /// [address].
  const new rack(this.address, String this.rackId) : slotId = null;

  /// The own switch of the effect [slotId] ([TrackEffect.slotId]) in the
  /// chain at [address].
  const new slot(this.address, String this.slotId) : rackId = null;

  /// The chain the switch is in.
  final FxAddress address;

  /// The rack, for a rack's switch.
  final String? rackId;

  /// The effect, for an effect's own switch.
  final String? slotId;

  @override
  List<Object?> get props => [address, rackId, slotId];
}

/// One effect setting in the rig that a control can move: row [param] of
/// the effect [slotId] ([TrackEffect.slotId]) in the chain at [address].
final class FxParamKey extends Equatable {
  /// The setting [param] of the effect [slotId] in the chain at [address].
  const new(this.address, this.slotId, this.param);

  /// The chain the effect is in.
  final FxAddress address;

  /// The effect.
  final String slotId;

  /// The setting's row.
  final int param;

  @override
  List<Object?> get props => [address, slotId, param];
}

/// What one control can turn on (#1723): the switches it turns on in one of
/// its two states ([whenOn]) and those it turns on in the other
/// ([whenOff]), turning each side off as it turns the other on.
///
/// A console binding or a MIDI knob has one side. An external switch with
/// Rack A active while On and Rack B active while Off (#1711), or a MIDI
/// button driving two racks with opposite ranges, has two.
///
/// A control can also move effect settings ([moves]): what an effect costs
/// can depend on them (the EQ's sections, `fxEqSectionsRunning`), so the
/// rig is charged as if each moved setting were at its costliest.
final class FxControlReach extends Equatable {
  /// Creates the reach of one control.
  const new({
    this.whenOn = const {},
    this.whenOff = const {},
    this.moves = const {},
  });

  /// The switches on while the control is on.
  final Set<FxSwitchKey> whenOn;

  /// The switches on while it is off.
  final Set<FxSwitchKey> whenOff;

  /// The effect settings the control moves.
  final Set<FxParamKey> moves;

  @override
  List<Object?> get props => [whenOn, whenOff, moves];
}

/// The states of [FxReach.states]. Each is a number with one bit per
/// alternation, for the side it has on. `on` gives, for each switch that
/// alternates, the bits of the sides that have it on: a state has the switch
/// on when it shares a bit with them.
typedef FxStates = ({List<int> states, Map<FxSwitchKey, int> on});

/// What the rig's controls can turn on, worked out from every control's
/// reach (#1723): what the effects budget reserves room for.
///
/// A switch some control turns on is [free]: charged as on, since a press
/// can turn it on at any time. A switch that one control alternates with
/// others, and no other control reaches, is in one of the [alternations]:
/// only one of its two sides is ever on from the presses, so the rig is
/// charged for the larger side, not for both ([states]).
final class FxReach extends Equatable {
  /// Works out the reach of [controls].
  ///
  /// A switch two controls reach, or one control on both sides, is [free]:
  /// another press can turn it on whatever the first control's state. A
  /// control left with one side after that alternates nothing, so its
  /// switches are free too. Past [maxAlternations], the rest are free: their
  /// sides are charged together, which over-reserves but never refuses a
  /// press.
  factory(Iterable<FxControlReach> controls) {
    final all = controls.toList();
    final seen = <FxSwitchKey, int>{};
    for (final control in all) {
      for (final key in [...control.whenOn, ...control.whenOff]) {
        seen[key] = (seen[key] ?? 0) + 1;
      }
    }
    final free = <FxSwitchKey>{};
    final alternations = <FxControlReach>[];
    for (final control in all) {
      final whenOn = {
        for (final key in control.whenOn)
          if (seen[key] == 1) key,
      };
      final whenOff = {
        for (final key in control.whenOff)
          if (seen[key] == 1) key,
      };
      if (whenOn.isNotEmpty &&
          whenOff.isNotEmpty &&
          alternations.length < maxAlternations) {
        alternations.add(FxControlReach(whenOn: whenOn, whenOff: whenOff));
        free
          ..addAll(control.whenOn.difference(whenOn))
          ..addAll(control.whenOff.difference(whenOff));
      } else {
        free
          ..addAll(control.whenOn)
          ..addAll(control.whenOff);
      }
    }
    final moved = <(FxAddress, String), Set<int>>{};
    for (final control in all) {
      for (final key in control.moves) {
        (moved[(key.address, key.slotId)] ??= {}).add(key.param);
      }
    }
    return FxReach._(
      Set.unmodifiable(free),
      List.unmodifiable(alternations),
      Map.unmodifiable({
        for (final MapEntry(:key, :value) in moved.entries)
          key: Set<int>.unmodifiable(value),
      }),
      Set.unmodifiable({
        for (final key in free) key.address,
        for (final pair in alternations)
          for (final key in [...pair.whenOn, ...pair.whenOff]) key.address,
        for (final (address, _) in moved.keys) address,
      }),
    );
  }

  const new _(this.free, this.alternations, this._moved, this._reached);

  /// No control reaches anything: only what is on is charged.
  static const FxReach none = FxReach._({}, [], {}, {});

  /// The most alternations worked out as such: each can triple the states
  /// [states] weighs (its two sides and the state the screen left it in).
  static const int maxAlternations = 6;

  /// The switches some control can turn on whenever it is pressed.
  final Set<FxSwitchKey> free;

  /// The controls that alternate two sides no other control reaches, each
  /// with only those sides.
  final List<FxControlReach> alternations;

  /// The settings some control moves, by chain and effect.
  final Map<(FxAddress, String), Set<int>> _moved;

  /// The chains with a switch or a setting some control reaches.
  final Set<FxAddress> _reached;

  /// Whether some control reaches a switch or a setting in the chain at
  /// [address].
  bool reaches(FxAddress address) => _reached.contains(address);

  /// The settings of the effect [slotId] in the chain at [address] that some
  /// control can move.
  Set<int> moved(FxAddress address, String? slotId) =>
      slotId == null ? const {} : _moved[(address, slotId)] ?? const {};

  /// Every state the presses can leave the [alternations] in: per
  /// alternation its On side, its Off side, and the switches on now ([isOn])
  /// when those are neither (the screen switched one since the last press,
  /// which the next press puts back). One state when nothing alternates.
  FxStates states(bool Function(FxSwitchKey key) isOn) {
    var states = [0];
    final on = <FxSwitchKey, int>{};
    var side = 1;
    for (final pair in alternations) {
      final keys = {...pair.whenOn, ...pair.whenOff};
      final now = keys.where(isOn).toSet();
      final sides = <int>[];
      for (final keysOn in [
        pair.whenOn,
        pair.whenOff,
        // Already one side, or less than one: weighing it changes nothing.
        if (!pair.whenOn.containsAll(now) && !pair.whenOff.containsAll(now))
          now,
      ]) {
        sides.add(side);
        for (final key in keysOn) {
          on[key] = (on[key] ?? 0) | side;
        }
        side <<= 1;
      }
      states = [
        for (final state in states)
          for (final side in sides) state | side,
      ];
    }
    return (states: states, on: on);
  }

  @override
  List<Object?> get props => [free, alternations, _moved];
}

/// Whether [after] only takes reach away from [before] (#1723): each of its
/// controls, in order, turns on and moves no more than one of [before]'s on
/// each side, each of [before]'s standing for one of them at most. What
/// deleting a binding, a MIDI mapping or a row, or emptying a store, leaves.
bool fxReachShrinks(List<FxControlReach> before, List<FxControlReach> after) {
  var at = 0;
  for (final control in after) {
    // A control that turns nothing on and moves nothing (a switch with no
    // activations) takes no reach.
    if (control.whenOn.isEmpty &&
        control.whenOff.isEmpty &&
        control.moves.isEmpty) {
      continue;
    }
    while (at < before.length &&
        !(before[at].whenOn.containsAll(control.whenOn) &&
            before[at].whenOff.containsAll(control.whenOff) &&
            before[at].moves.containsAll(control.moves))) {
      at++;
    }
    if (at == before.length) return false;
    at++;
  }
  return true;
}
