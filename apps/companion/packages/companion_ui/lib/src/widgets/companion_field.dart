import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/focus_ring.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Where the player writes one line, such as a name.
class CompanionField extends StatelessWidget {
  /// Creates a [CompanionField].
  const new({
    required this.controller,
    required this.label,
    required this.maxLength,
    this.focusNode,
    this.autofocus = false,
    this.keyboardType,
    this.onSubmitted,
    this.onTapOutside,
    super.key,
  });

  /// What is in it.
  final TextEditingController controller;

  /// What a screen reader calls it.
  final String label;

  /// The most characters it takes.
  final int maxLength;

  /// Whether the player writes in it.
  final FocusNode? focusNode;

  /// Whether the player writes in it as soon as it is there.
  final bool autofocus;

  /// The keyboard to write with. That for words when null.
  final TextInputType? keyboardType;

  /// Called when the keyboard says it is done.
  final ValueChanged<String>? onSubmitted;

  /// Called when the player taps anything else.
  final VoidCallback? onTapOutside;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final corner = context.spacing.tileCorner;
    return FocusRing(
      radius: corner,
      always: true,
      child: MergeSemantics(
        child: Semantics(
          label: label,
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: autofocus,
            keyboardType: keyboardType,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            inputFormatters: [LengthLimitingTextInputFormatter(maxLength)],
            style: context.type.field,
            onSubmitted: onSubmitted,
            onTapOutside: onTapOutside == null ? null : (_) => onTapOutside!(),
            decoration: InputDecoration(
              filled: true,
              fillColor: context.colors.well,
              contentPadding: EdgeInsets.symmetric(
                horizontal: scale(16),
                vertical: scale(15),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(corner),
                borderSide: BorderSide.none,
                gapPadding: 0,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
