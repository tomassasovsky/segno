import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// A field with its name above it.
class const ConnectField({
  required final TextEditingController controller,
  required final String label,
  required final ValueChanged<String> onSubmitted,
  final ValueChanged<String>? onChanged,
  final FocusNode? focusNode,
  final String? hint,
  final TextStyle? style,
  final bool autofocus = false,
  final TextInputType? keyboardType,
  final Iterable<String>? autofillHints,
  final List<TextInputFormatter>? inputFormatters,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final corner = context.spacing.tileCorner;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: scale(6),
      children: [
        ExcludeSemantics(
          child: Text(
            label,
            style: context.type.small.copyWith(color: colors.sub),
          ),
        ),
        FocusRing(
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
                textInputAction: TextInputAction.go,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: autofillHints,
                inputFormatters: inputFormatters,
                style: style ?? context.type.field,
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: context.type.field.copyWith(color: colors.dim),
                  filled: true,
                  fillColor: colors.well,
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
        ),
      ],
    );
  }
}
