import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The tappable box of a field on the Pedals tab.
///
/// The editor under the pedal map has its own sizes (SEG-197, O3): a field is
/// 72 px high, where the app's fields elsewhere are 96. The map, one row of
/// fields and the control tiles do not fit in the frame at 96.
class PedalFieldSurface extends StatelessWidget {
  /// Creates a [PedalFieldSurface].
  const new({
    required this.semanticLabel,
    required this.semanticValue,
    required this.onTap,
    required this.child,
    this.boxHeight = height,
    super.key,
  });

  /// The field's height on the Pedals tab.
  static const double height = 72;

  /// This box's height: [height], or less for a field beside a smaller one.
  final double boxHeight;

  /// What the field edits, for a screen reader.
  final String semanticLabel;

  /// What the field holds now, for a screen reader.
  final String semanticValue;

  /// Opens the field's picker.
  final VoidCallback onTap;

  /// What the box shows.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Semantics(
      button: true,
      label: semanticLabel,
      value: semanticValue,
      child: LoopFocusable(
        onActivate: onTap,
        radius: 10,
        child: Material(
          color: surface.cardHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: surface.borderStrong),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: SizedBox(height: boxHeight, child: child),
          ),
        ),
      ),
    );
  }
}

/// The name over a field on the Pedals tab: Press, Hold, Active, Pressed.
class PedalFieldLabel extends StatelessWidget {
  /// Creates a [PedalFieldLabel].
  const new(this.text, {super.key});

  /// The label's height, and the gap under it before the field.
  static const double band = 34;

  /// The field's name.
  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: band,
    child: Align(
      alignment: Alignment.topLeft,
      child: AppText(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.surface.textSecondary,
          fontSize: 22,
          height: 28 / 22,
        ),
      ),
    ),
  );
}

/// A value field on the Pedals tab: an optional name over a 72 px box that
/// shows the value and opens its picker.
class PedalField extends StatelessWidget {
  /// Creates a [PedalField].
  const new({
    required this.value,
    required this.onTap,
    required this.semanticLabel,
    this.label,
    this.fontSize = 26,
    this.inset = 22,
    this.height = PedalFieldSurface.height,
    super.key,
  });

  /// The name drawn over the box, or `null` for a box alone.
  final String? label;

  /// What the field edits, for a screen reader.
  final String semanticLabel;

  /// What the field holds now.
  final String value;

  /// Opens the picker.
  final VoidCallback onTap;

  /// The value's size.
  final double fontSize;

  /// The space before the value.
  final double inset;

  /// The box's height.
  final double height;

  /// The chevron's size and the space after it.
  static const double _chevron = 24;
  static const double _chevronInset = 18;

  /// How many lines a value may take, and their height as a multiple of
  /// the font size.
  static const int valueLines = 2;
  static const double valueLineHeight = 1.15;

  /// The width the value has in a field [fieldWidth] wide whose value
  /// starts [inset] in. A value that needs more wraps.
  static double valueWidth(double fieldWidth, {double inset = 22}) =>
      fieldWidth - inset - _valueGap - _chevron - _chevronInset;

  static const double _valueGap = 6;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label case final label?) PedalFieldLabel(label),
        PedalFieldSurface(
          semanticLabel: semanticLabel,
          semanticValue: value,
          onTap: onTap,
          boxHeight: height,
          child: Row(
            children: [
              SizedBox(width: inset),
              Expanded(
                child: AppText(
                  value,
                  // A value that needs more than the line wraps to a
                  // second one: two lines at 26 px fit the 72 px box. Past
                  // that (a long track name) it ends in an ellipsis.
                  maxLines: valueLines,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: fontSize,
                    height: valueLineHeight,
                  ),
                ),
              ),
              const SizedBox(width: _valueGap),
              Icon(
                LucideIcons.chevronDown,
                size: _chevron,
                color: surface.textSecondary,
              ),
              const SizedBox(width: _chevronInset),
            ],
          ),
        ),
      ],
    );
  }
}

/// What the editor under the map is editing: its name, and in which modes it
/// applies.
class PedalEditorHeading extends StatelessWidget {
  /// Creates a [PedalEditorHeading].
  const new({required this.name, required this.sub, super.key});

  /// The pedal's name, or the jack's.
  final String name;

  /// The modes it applies in.
  final String sub;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 42,
          child: Align(
            alignment: Alignment.centerLeft,
            child: AppText(
              name,
              key: const Key('pedal_setup_selected'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: surface.textPrimary,
                fontSize: 30,
                height: 1,
              ),
            ),
          ),
        ),
        AppText(
          sub,
          key: const Key('pedal_setup_selected_sub'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: surface.textSecondary,
            fontSize: 18,
            height: 24 / 18,
          ),
        ),
      ],
    );
  }
}
