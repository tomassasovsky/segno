import 'package:meta/meta.dart';

/// The note value Quantize moves a recorded loop's notes to (SEG-306). Not
/// `GridDivision`, which is when a Record press acts.
enum LoopQuantizeNote {
  /// The loop plays as recorded.
  off,

  /// Quarter notes.
  quarter,

  /// Eighth notes.
  eighth,

  /// Eighth-note triplets.
  eighthTriplet,

  /// Sixteenth notes.
  sixteenth,

  /// Sixteenth-note triplets.
  sixteenthTriplet,
}

/// A Quantize setting (SEG-306): the note value a recorded loop's notes move
/// to and how far.
@immutable
class LoopQuantize {
  /// Creates a setting that moves notes [amount] percent of the way to the
  /// nearest line of [note].
  const new(this.note, {this.amount = 100});

  /// The loop plays as recorded.
  static const off = LoopQuantize(LoopQuantizeNote.off);

  /// The note value; [LoopQuantizeNote.off] keeps [amount] for when it is
  /// turned on again.
  final LoopQuantizeNote note;

  /// How far a note moves to its line, in percent: 0 to 100.
  final int amount;

  /// Whether [amount] is one a setting can hold.
  bool get isValid => amount >= 0 && amount <= 100;

  /// A stable integer for persistence: the note's place in
  /// [LoopQuantizeNote.values] times 1000, plus [amount].
  int get code => note.index * 1000 + amount;

  /// The setting for a persisted [code]; null for one no setting has.
  static LoopQuantize? fromCode(int code) {
    final note = code ~/ 1000;
    if (code < 0 || note >= LoopQuantizeNote.values.length) return null;
    final setting = LoopQuantize(
      LoopQuantizeNote.values[note],
      amount: code % 1000,
    );
    return setting.isValid ? setting : null;
  }

  @override
  bool operator ==(Object other) =>
      other is LoopQuantize && note == other.note && amount == other.amount;

  @override
  int get hashCode => Object.hash(note, amount);

  @override
  String toString() => 'LoopQuantize(${note.name}, $amount%)';
}
