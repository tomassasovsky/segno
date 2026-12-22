import 'package:controller_repository/controller_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/control/binding/midi_learn.dart';

/// The route/draft lifetime that pauses one device's remote assignments.
class MidiEdit extends Equatable {
  /// Creates an editor owned by [owner].
  const new({
    required this.device,
    required this.owner,
    this.learn,
    this.learnTimedOut = false,
    this.incoming = const [],
  });

  /// Stable device identity.
  final String device;

  /// Route/draft owner; an older page cannot end a replacement editor.
  final Object owner;

  /// Learning capture, if any.
  final MidiLearn? learn;

  /// Whether the last capture expired without receiving a complete input.
  final bool learnTimedOut;

  /// The last messages the device sent since the editor opened, newest first,
  /// at most [incomingLimit].
  final List<MidiControlEvent> incoming;

  /// How many messages [incoming] keeps.
  static const int incomingLimit = 4;

  /// Replaces or clears Learn within the same editor lifetime.
  MidiEdit withLearn(MidiLearn? learn, {bool timedOut = false}) => MidiEdit(
    device: device,
    owner: owner,
    learn: learn,
    learnTimedOut: timedOut,
    incoming: incoming,
  );

  /// Replaces what came in within the same editor lifetime.
  MidiEdit withIncoming(List<MidiControlEvent> incoming) => MidiEdit(
    device: device,
    owner: owner,
    learn: learn,
    learnTimedOut: learnTimedOut,
    incoming: incoming,
  );

  @override
  List<Object?> get props => [device, owner, learn, learnTimedOut, incoming];
}

/// Explicit confirmed Save outcome; equality of live values is not a receipt.
class MidiSaveResult {
  /// A confirmed mutation, including the committed identity for a new mapping.
  const new saved({this.mappingId}) : saved = true, error = null;

  /// A refused mutation; the complete editor draft should remain open.
  const new refused(this.error) : saved = false, mappingId = null;

  /// A mutation refused because the effects the mappings could switch on
  /// would not fit the effects budget (#1723); nothing was saved.
  const new overBudget()
    : saved = false,
      mappingId = null,
      error = overBudgetError;

  /// The [error] of [MidiSaveResult.overBudget].
  static const overBudgetError = 'fxBudget';

  /// Whether storage confirmed the requested envelope.
  final bool saved;

  /// Stable identity allocated by the serialized Save transaction.
  final String? mappingId;

  /// A refusal description, independent of current-value equality.
  final String? error;
}
