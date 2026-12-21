import 'package:controller_repository/controller_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/binding_scope.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// [BindingBehavior] — toggle vs momentary — is re-exported from
/// `controller_repository`, where part 7 moved it so a discrete MIDI CC and a
/// footswitch mean the SAME two things by the same names. Callers that import
/// this library for `PedalBinding` keep getting it from here.

export 'package:controller_repository/controller_repository.dart'
    show BindingBehavior;
export 'package:segno/control/binding/binding_scope.dart' show BindingScope;

/// Which control a binding is keyed to.
///
/// Track buttons are keyed PER BANK (A3) — `track1` in bank A and `track1` in
/// bank B are two independently bindable controls, because they already act on
/// two different channels. Every other button is keyed per-button, with a null
/// [bank].
///
/// `PedalBindingSet` drops a key on MODE or Bank (B12), so those two are never
/// remappable no matter what a persisted blob claims.
class PedalBindingKey extends Equatable {
  /// Creates a key on [button], within [bank] for a track button.
  const new({required this.button, this.bank});

  /// Rebuilds a key from its [toJson] map, or `null` when the map does not
  /// describe a bindable control (unknown button, or a bank coordinate that
  /// disagrees with the button's own keying rule).
  static PedalBindingKey? fromJson(Map<String, dynamic> json) {
    final rawButton = json['button'];
    if (rawButton is! String) return null;
    PedalButton? button;
    for (final value in PedalButton.values) {
      if (value.name == rawButton) button = value;
    }
    if (button == null) return null;
    final rawBank = json['bank'];
    final bank = rawBank is num ? rawBank.toInt() : null;
    if (isBankKeyed(button)) {
      if (bank == null || bank < 0 || bank >= bankCount) return null;
      return PedalBindingKey(button: button, bank: bank);
    }
    // A stray bank on a per-button control is corruption rather than a
    // second key: honoring it would let one button hold two bindings the
    // assignment screen can never show side by side.
    if (bank != null) return null;
    return PedalBindingKey(button: button);
  }

  /// How many banks the plate has — mirrors `ControlState.bankCount`, kept
  /// local so the binding model stays pure data with no cubit dependency.
  static const int bankCount = 2;

  /// The track footswitches, the only per-bank-keyed controls (A3).
  static const Set<PedalButton> trackButtons = {
    PedalButton.track1,
    PedalButton.track2,
    PedalButton.track3,
    PedalButton.track4,
  };

  /// The controls that can never carry a binding (B12): MODE is the only way
  /// out of FX mode, and Bank is the only way to reach the other four track
  /// buttons. A binding on either could strand the performer in a mode with
  /// no exit, so the model refuses to hold one at all.
  static const Set<PedalButton> unbindable = {
    PedalButton.mode,
    PedalButton.bank,
  };

  /// The rear switches that keep their own job in FX mode (`FxPedals`):
  /// Rec/Play, Stop and Undo never turn an effect on or off, so a binding on
  /// one is refused like a binding on MODE or Bank.
  static const Set<PedalButton> keepsItsJob = {
    PedalButton.recPlay,
    PedalButton.stop,
    PedalButton.undo,
  };

  /// The controls that can carry a HOLD assignment beside their press
  /// (accepted design, controls 1 and 3).
  ///
  /// The four track footswitches, and only those. Every other switch is
  /// excluded for a reason the accepted design gives:
  ///
  /// - Record/Play and Stop "retain their immediate contact behavior", so
  ///   neither may wait for a release to learn whether the foot is holding.
  ///   Delaying a rhythm-sensitive command to accommodate a hold is
  ///   explicitly not approved.
  /// - Undo, Stop, MODE and Bank already carry a long-press SYSTEM gesture
  ///   (redo, restore-all chains, the FX door, performance recording). A
  ///   remap overrides a button's contextual default, never the system
  ///   gesture layered above it, so a second hold has nowhere to go.
  /// - Clear is the one irreversible stomp on the plate and is inert in the
  ///   mode bindings dispatch in at all.
  /// - MODE and Bank cannot hold a binding of any kind ([unbindable]).
  static const Set<PedalButton> holdable = trackButtons;

  /// Whether [button] is keyed per bank rather than per button.
  static bool isBankKeyed(PedalButton button) => trackButtons.contains(button);

  /// The control this binding is keyed to.
  final PedalButton button;

  /// The bank this key applies to — non-null exactly for a track button.
  final int? bank;

  /// Serializes this key to a JSON map; the bank is omitted when the button
  /// is not bank-keyed, never written as null.
  Map<String, dynamic> toJson() => {
    'button': button.name,
    if (bank != null) 'bank': bank,
  };

  @override
  List<Object?> get props => [button, bank];
}

/// One remap: pressing [key] acts on [target] with [behavior], instead of that
/// button's contextual FX-mode default.
///
/// The [target] rides as an opaque canonical-JSON string, NOT as a decoded
/// [FxBindingTarget] — that is what lets the whole set persist through
/// `pedal_repository` / the session blob without those layers gaining a looper
/// dependency (VGV). Decode at the point of use with [decodeTarget]; a `null`
/// there is a stale binding (the chain or slot it named is gone), which stomps
/// as a no-op with an unlit LED and shows in the assignment screen as a broken
/// row (R25).
///
/// ## Momentary capture/restore (B1)
///
/// A [BindingBehavior.momentary] press captures the target's CURRENT enabled
/// state and enables it; the release writes the captured state back. The
/// capture is a plain snapshot, so overlapping writers are LAST-WRITER-WINS: if
/// a UI toggle (or a second binding on the same target) changes the target
/// while the foot is down, the release still restores what THIS press saw, and
/// the other writer's change is overwritten. That is deliberate — the
/// alternative, reconciling concurrent intent, has no reading a performer could
/// predict from the pedal alone. Releasing always writes, so a held momentary
/// can never outlive its press; see `ControlCubit`'s single release-all point
/// for the cases where the release never arrives.
class PedalBinding extends Equatable {
  /// Creates a binding of [key] to [target], optionally with a [holdTarget]
  /// on the same switch.
  factory({
    required PedalBindingKey key,
    required String target,
    BindingBehavior behavior = BindingBehavior.toggle,
    BindingScope scope = BindingScope.fixed,
    String? holdTarget,
    BindingBehavior holdBehavior = BindingBehavior.toggle,
    BindingScope holdScope = BindingScope.fixed,
  }) {
    if (holdTarget != null && (holdTarget.isEmpty || !canHold(key, behavior))) {
      throw ArgumentError.value(holdTarget, 'holdTarget', 'invalid Hold');
    }
    if (holdTarget == null &&
        (holdBehavior != BindingBehavior.toggle ||
            holdScope != BindingScope.fixed)) {
      throw ArgumentError.value(
        holdTarget,
        'holdTarget',
        'missing Hold target',
      );
    }
    return PedalBinding._(
      key: key,
      target: target,
      behavior: behavior,
      scope: scope,
      holdTarget: holdTarget,
      holdBehavior: holdTarget == null ? BindingBehavior.toggle : holdBehavior,
      holdScope: holdTarget == null ? BindingScope.fixed : holdScope,
    );
  }

  const new _({
    required this.key,
    required this.target,
    required this.behavior,
    required this.scope,
    required this.holdTarget,
    required this.holdBehavior,
    required this.holdScope,
  });

  /// Rebuilds a binding from its [toJson] map, or `null` when the map does
  /// not describe one (unusable key, or a missing/empty target).
  ///
  /// An invalid Hold rejects the whole record, so loading cannot silently
  /// turn a saved Press/Hold pair into a different one-action assignment.
  static PedalBinding? fromJson(Map<String, dynamic> json) {
    final key = PedalBindingKey.fromJson(json);
    if (key == null) return null;
    final target = json['target'];
    if (target is! String || target.isEmpty) return null;
    final rawBehavior = json['behavior'];
    if (rawBehavior != null && rawBehavior is! String) return null;
    if (rawBehavior is String &&
        !BindingBehavior.values.any((value) => value.name == rawBehavior)) {
      return null;
    }
    final rawScope = json['scope'];
    if (rawScope != null &&
        (rawScope is! String ||
            !BindingScope.values.any((value) => value.name == rawScope))) {
      return null;
    }
    final behavior = BindingBehavior.fromName(rawBehavior as String?);
    final rawHold = json['holdTarget'];
    if (rawHold == null &&
        (json.containsKey('holdBehavior') || json.containsKey('holdScope'))) {
      return null;
    }
    if (rawHold != null &&
        (rawHold is! String || rawHold.isEmpty || !canHold(key, behavior))) {
      return null;
    }
    final hold = rawHold as String?;
    final rawHoldBehavior = json['holdBehavior'];
    if (rawHoldBehavior != null &&
        (rawHoldBehavior is! String ||
            !BindingBehavior.values.any(
              (value) => value.name == rawHoldBehavior,
            ))) {
      return null;
    }
    final rawHoldScope = json['holdScope'];
    if (rawHoldScope != null &&
        (rawHoldScope is! String ||
            !BindingScope.values.any((value) => value.name == rawHoldScope))) {
      return null;
    }
    return PedalBinding(
      key: key,
      target: target,
      behavior: behavior,
      scope: BindingScope.fromName(rawScope as String?),
      holdTarget: hold,
      holdBehavior: BindingBehavior.fromName(rawHoldBehavior as String?),
      holdScope: BindingScope.fromName(rawHoldScope as String?),
    );
  }

  /// Whether a binding on [key] with press [behavior] may carry a hold.
  ///
  /// Two rules, both from the accepted design. The switch has to be one the
  /// design gives a hold to at all ([PedalBindingKey.holdable]); and the press
  /// cannot be momentary, because holding IS the momentary gesture — a
  /// momentary press enables its target for exactly as long as the foot is
  /// down, so there is no hold left to assign and no press to defer.
  static bool canHold(PedalBindingKey key, BindingBehavior behavior) =>
      PedalBindingKey.holdable.contains(key.button) &&
      behavior != BindingBehavior.momentary;

  /// The control this binding is keyed to.
  final PedalBindingKey key;

  /// The bound target as its canonical-JSON string (see the class doc).
  ///
  /// Kept even when it no longer resolves: a stale binding stays in the set so
  /// the assignment screen can offer rebind and clear on it, rather than
  /// vanishing and leaving the user to guess what they had bound (R25).
  final String target;

  /// Whether the press latches or is held.
  final BindingBehavior behavior;

  /// Which track the press acts on — the one it names, or whatever is
  /// selected when it fires.
  final BindingScope scope;

  /// The target a HOLD on this switch acts on, or `null` when the switch
  /// carries only a press.
  ///
  /// A binding with a hold moves its PRESS action to the release: until the
  /// threshold passes, neither half is known to be the one the foot meant,
  /// and the accepted design is explicit that holding must not first execute
  /// the short action. A binding without one keeps its press on contact.
  final String? holdTarget;

  /// Whether the hold latches or is held. Meaningless when [holdTarget] is
  /// null.
  final BindingBehavior holdBehavior;

  /// Which track the hold acts on. Meaningless when [holdTarget] is null.
  final BindingScope holdScope;

  /// Whether this switch carries a hold as well as a press.
  bool get hasHold => holdTarget != null;

  /// The decoded press target, or `null` when the string no longer parses.
  FxBindingTarget? decodeTarget() => FxBindingTarget.tryParse(target);

  /// The decoded hold target, or `null` when there is none or it no longer
  /// parses.
  FxBindingTarget? decodeHoldTarget() =>
      holdTarget == null ? null : FxBindingTarget.tryParse(holdTarget!);

  /// Returns a copy with the given fields replaced.
  ///
  /// [clearHold] drops the hold, which `holdTarget: null` cannot express.
  PedalBinding copyWith({
    String? target,
    BindingBehavior? behavior,
    BindingScope? scope,
    String? holdTarget,
    BindingBehavior? holdBehavior,
    BindingScope? holdScope,
    bool clearHold = false,
  }) {
    final nextBehavior = behavior ?? this.behavior;
    final nextHold = clearHold ? null : holdTarget ?? this.holdTarget;
    return PedalBinding(
      key: key,
      target: target ?? this.target,
      behavior: nextBehavior,
      scope: scope ?? this.scope,
      holdTarget: nextHold,
      holdBehavior: clearHold
          ? BindingBehavior.toggle
          : holdBehavior ?? this.holdBehavior,
      holdScope: clearHold ? BindingScope.fixed : holdScope ?? this.holdScope,
    );
  }

  /// Serializes this binding to a JSON map — the key's own fields, flattened,
  /// plus the press target and behavior, and the hold when there is one.
  Map<String, dynamic> toJson() => {
    ...key.toJson(),
    'target': target,
    'behavior': behavior.name,
    // The current compact encoding omits the default scope.
    if (scope != BindingScope.fixed) 'scope': scope.name,
    if (holdTarget != null) ...{
      'holdTarget': holdTarget,
      'holdBehavior': holdBehavior.name,
      if (holdScope != BindingScope.fixed) 'holdScope': holdScope.name,
    },
  };

  @override
  List<Object?> get props => [
    key,
    target,
    behavior,
    scope,
    holdTarget,
    holdBehavior,
    holdScope,
  ];
}
