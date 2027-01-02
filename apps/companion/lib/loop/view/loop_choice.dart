import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The choices of one setting over the whole width of a card, each as wide as
/// its word needs.
class const LoopChoice<T extends Object>({
  required final Map<T, String> choices,
  required final T chosen,

  /// Null when it cannot be set now.
  required final ValueChanged<T>? onChosen,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionSegmented<T>(
    segments: choices,
    selected: chosen,
    onSelected: onChosen,
    expanded: true,
    even: false,
    onCard: true,
  );
}
