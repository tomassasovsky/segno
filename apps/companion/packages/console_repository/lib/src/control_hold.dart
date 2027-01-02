import 'package:companion_protocol/companion_protocol.dart';

/// A finger on a control, from its touch until it lifts: one step to undo.
///
/// From the first [turn] until the answer to the last one, the control's value
/// in the repository is what was turned last, and what the console says of it
/// waits. Its text is still the console's newest.
abstract interface class ControlHold {
  /// Sends the control's new value. At most 25 a second leave, and always the
  /// last one. It does nothing once the hold has [ended].
  void turn(Command command);

  /// The finger lifts. The answer to the last value, or null when none was
  /// sent.
  Future<CommandAnswer?> release();

  /// Whether nothing more can be turned. It was released, or the console
  /// changed so much that the finger has to lift first: it loaded something
  /// else, started again, or lost the link. The control's value is then the
  /// console's again. A touch without a link has ended too.
  bool get ended;
}
