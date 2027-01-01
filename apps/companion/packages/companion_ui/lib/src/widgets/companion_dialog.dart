import 'dart:math' as math;

import 'package:companion_ui/src/icons/companion_icons.dart';
import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_button.dart';
import 'package:companion_ui/src/widgets/focus_ring.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Opens a dialog. A tap beside it, the escape key and the back gesture close
/// it, and the future then holds null.
Future<T?> showCompanionDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  barrierColor: context.colors.scrim,
  animationStyle: AnimationStyle.noAnimation,
  builder: builder,
);

/// A card over the page, with a title.
class CompanionDialog extends StatelessWidget {
  /// Creates a [CompanionDialog].
  const new({
    required this.title,
    required this.child,
    this.closeLabel,
    this.actions = const [],
    this.scrolls = true,
    super.key,
  });

  /// What it is about.
  final String title;

  /// What a screen reader says for the cross that closes it. Null for a dialog
  /// that is closed by its [actions].
  final String? closeLabel;

  /// The buttons at its end.
  final List<Widget> actions;

  /// Whether [child] scrolls when there is no room for it. A child that
  /// scrolls by itself says false.
  final bool scrolls;

  /// What is in it.
  final Widget child;

  /// Room around [child] for the ring of the keyboard, which a scrolling view
  /// would cut off.
  static const double _ring = 6;

  /// Below this height the whole card scrolls, not only [child]: the keyboard
  /// of a phone on its side leaves less than a name needs.
  static const double _leastHeight = 240;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final spacing = context.spacing;
    final wide = context.isWide;
    final pad = wide ? spacing.dialog : spacing.dialogPhone;
    final corner = BorderRadius.circular(
      wide ? spacing.dialogCorner : scale(24),
    );
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(12),
      constraints: BoxConstraints(
        maxWidth: scale(820),
        maxHeight: math.min(MediaQuery.heightOf(context) * .88, scale(800)),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          borderRadius: corner,
          boxShadow: const [
            BoxShadow(offset: Offset(0, 40), blurRadius: 80),
            // The hairline around it.
            BoxShadow(color: Color(0x14FFFFFF), spreadRadius: 1),
          ],
        ),
        child: LayoutBuilder(
          builder: (context, room) => SingleChildScrollView(
            primary: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.max(room.maxHeight, scale(_leastHeight)),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: pad - _ring,
                  vertical: pad,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: scale(14) - _ring,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _ring),
                      child: Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              namesRoute: true,
                              child: Text(title, style: context.type.dialog),
                            ),
                          ),
                          if (closeLabel case final label?)
                            CompanionButton.icon(
                              icon: CompanionIcons.close,
                              label: label,
                              onPressed: () => Navigator.pop(context),
                            ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: scrolls
                          ? SingleChildScrollView(
                              padding: const EdgeInsets.all(_ring),
                              child: child,
                            )
                          : Padding(
                              padding: const EdgeInsets.all(_ring),
                              child: child,
                            ),
                    ),
                    if (actions.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: _ring),
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          spacing: spacing.gap,
                          runSpacing: spacing.gap,
                          children: actions,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for a name. The future holds it, without the space around it, or null
/// when nothing was named.
Future<String?> showNameDialog({
  required BuildContext context,
  required String title,
  required String name,
  required String fieldLabel,
  required String saveLabel,
  required String cancelLabel,
  required String emptyError,
}) => showCompanionDialog<String>(
  context: context,
  builder: (_) => _NameDialog(
    title: title,
    name: name,
    fieldLabel: fieldLabel,
    saveLabel: saveLabel,
    cancelLabel: cancelLabel,
    emptyError: emptyError,
  ),
);

/// The most characters a name has.
const int kNameLength = 32;

class const _NameDialog({
  required final String title,
  required final String name,
  required final String fieldLabel,
  required final String saveLabel,
  required final String cancelLabel,
  required final String emptyError,
}) extends StatefulWidget {
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.name,
  )..selection = TextSelection(baseOffset: 0, extentOffset: widget.name.length);
  bool _missing = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() {
    final name = _text.text.trim();
    if (name.isEmpty) return setState(() => _missing = true);
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final corner = context.spacing.tileCorner;
    return CompanionDialog(
      title: widget.title,
      actions: [
        CompanionButton(
          label: widget.cancelLabel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: widget.saveLabel,
          ground: CompanionButtonGround.ink,
          onPressed: _save,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: scale(14),
        children: [
          FocusRing(
            radius: corner,
            always: true,
            child: MergeSemantics(
              child: Semantics(
                label: widget.fieldLabel,
                child: TextField(
                  controller: _text,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(kNameLength),
                  ],
                  style: context.type.field,
                  onSubmitted: (_) => _save(),
                  decoration: InputDecoration(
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
          if (_missing)
            Semantics(
              liveRegion: true,
              child: Text(
                widget.emptyError,
                style: context.type.label.copyWith(color: colors.error),
              ),
            ),
        ],
      ),
    );
  }
}
