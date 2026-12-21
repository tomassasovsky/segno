import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// Which built-in pedal an assignment is keyed to: its Custom mode Press and
/// Hold, its FX mode controls and its Custom colours.
///
/// Track buttons are keyed PER BANK (A3) — `track1` in bank A and `track1` in
/// bank B are two independently assignable controls, because they already act
/// on two different channels. Every other button is keyed per-button, with a
/// null [bank].
///
/// `PedalSetup` refuses a key on MODE or Bank ([unbindable]), so those two
/// are never assignable no matter what a persisted blob claims.
class PedalBindingKey extends Equatable {
  /// Creates a key on [button], within [bank] for a track button.
  const new({required this.button, this.bank});

  /// Rebuilds a key from its [toJson] map, or `null` when the map does not
  /// describe an assignable control (unknown button, or a bank coordinate that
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
    // second key: honoring it would let one button hold two assignments the
    // Pedals screen can never show side by side.
    if (bank != null) return null;
    return PedalBindingKey(button: button);
  }

  /// How many banks the plate has — mirrors `ControlState.bankCount`, kept
  /// local so the pedal model stays pure data with no cubit dependency.
  static const int bankCount = 2;

  /// The track footswitches, the only per-bank-keyed controls (A3).
  static const Set<PedalButton> trackButtons = {
    PedalButton.track1,
    PedalButton.track2,
    PedalButton.track3,
    PedalButton.track4,
  };

  /// The controls that can never carry an assignment (B12): MODE is the only
  /// way out of FX mode, and Bank is the only way to reach the other four
  /// track buttons. An assignment on either could strand the performer in a
  /// mode with no exit, so the model refuses to hold one at all.
  static const Set<PedalButton> unbindable = {
    PedalButton.mode,
    PedalButton.bank,
  };

  /// Whether [button] is keyed per bank rather than per button.
  static bool isBankKeyed(PedalButton button) => trackButtons.contains(button);

  /// The control this key names.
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
