import 'package:flutter/widgets.dart';

/// The console encoder turned [delta] detents (positive is clockwise) while a
/// control has focus.
///
/// Only a control holding a draft takes it (the accepted rule: press enters a
/// draft, turn adjusts, press commits). Anywhere else the turn moves focus, so
/// controls register an [EncoderDraftAction] that is enabled only mid-draft.
class EncoderTurnIntent extends Intent {
  /// Creates an [EncoderTurnIntent].
  const new(this.delta);

  /// Signed detents; positive is clockwise.
  final int delta;
}

/// Handles [EncoderTurnIntent] while [isDrafting] says a draft is open.
class EncoderDraftAction extends Action<EncoderTurnIntent> {
  /// Creates an [EncoderDraftAction].
  new({required this.isDrafting, required this.onTurn});

  /// Whether the control currently holds a draft the turn should adjust.
  final bool Function() isDrafting;

  /// Adjusts the draft by the signed detents.
  final ValueChanged<int> onTurn;

  @override
  bool isEnabled(EncoderTurnIntent intent) => isDrafting();

  @override
  void invoke(EncoderTurnIntent intent) => onTurn(intent.delta);
}

/// The console encoder pressed on the stage while a layer over the stage has
/// focus: the stage menu closes, the locked stage shows how to unlock. A
/// press with no such layer focused opens Settings.
class StageEncoderPressIntent extends Intent {
  /// Creates a [StageEncoderPressIntent].
  const new();
}

/// The console encoder turned [delta] detents on the stage while a layer
/// with its own controls (the stage menu) has focus: the turn moves focus
/// between them. With no such layer focused the turn is master volume.
class StageEncoderTurnIntent extends Intent {
  /// Creates a [StageEncoderTurnIntent].
  const new(this.delta);

  /// Signed detents; positive is clockwise.
  final int delta;
}
