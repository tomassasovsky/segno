import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// A text of a song that is changed where it stands. One go at it ends when
/// the player taps anything else, and the keyboard goes with it.
class const SongTextField({
  required final String text,

  /// What a screen reader calls it.
  required final String label,
  required final TextStyle style,
  required final ValueChanged<String> onChanged,
  required final VoidCallback onDone,

  /// The most characters. Null for a text of many lines, which has no limit.
  final int? maxLength,
  final String? hint,
  super.key,
}) extends StatefulWidget {
  @override
  State<SongTextField> createState() => _SongTextFieldState();
}

class _SongTextFieldState extends State<SongTextField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.text,
  );
  late final FocusNode _focus = FocusNode()..addListener(_onFocus);

  void _onFocus() {
    if (!_focus.hasFocus) widget.onDone();
  }

  @override
  void didUpdateWidget(SongTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // While the player types, both are the same. An undo makes them differ.
    if (widget.text != _text.text) _text.text = widget.text;
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final maxLength = widget.maxLength;
    final isLong = maxLength == null;
    return FocusRing(
      radius: context.scale(6),
      always: true,
      child: MergeSemantics(
        child: Semantics(
          label: widget.label,
          child: TextField(
            controller: _text,
            focusNode: _focus,
            style: widget.style,
            onChanged: widget.onChanged,
            onTapOutside: (_) => _focus.unfocus(),
            maxLines: isLong ? null : 1,
            expands: isLong,
            textAlignVertical: isLong ? TextAlignVertical.top : null,
            textCapitalization: TextCapitalization.sentences,
            keyboardType: isLong ? TextInputType.multiline : TextInputType.text,
            textInputAction: isLong
                ? TextInputAction.newline
                : TextInputAction.done,
            inputFormatters: [
              if (maxLength != null)
                LengthLimitingTextInputFormatter(maxLength),
            ],
            decoration: InputDecoration(
              hintText: widget.hint,
              hintStyle: widget.style.copyWith(color: context.colors.dim),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 2,
                vertical: isLong ? 2 : context.scale(10),
              ),
              border: InputBorder.none,
            ),
          ),
        ),
      ),
    );
  }
}
