import 'dart:math' as math;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_tap.dart';
import 'package:material_ui/material_ui.dart';

/// A few choices beside each other, of which one is chosen.
class CompanionSegmented<T extends Object> extends StatelessWidget {
  /// Creates a [CompanionSegmented].
  const new({
    required this.segments,
    required this.selected,
    required this.onSelected,
    this.expanded = false,
    this.even = true,
    this.onCard = false,
    super.key,
  });

  /// The choices, each with its word.
  final Map<T, String> segments;

  /// The chosen one.
  final T selected;

  /// Called with the one that was tapped. Null when nothing can be chosen now.
  final ValueChanged<T>? onSelected;

  /// Whether it takes the whole width.
  final bool expanded;

  /// Whether that width is shared equally. Otherwise each gets what its word
  /// needs, and only the rest is shared.
  final bool even;

  /// Whether it lies on a card, whose colour it has everywhere else.
  final bool onCard;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final padding = scale(expanded ? 6 : 16);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: onCard ? colors.well : colors.card,
        borderRadius: BorderRadius.circular(context.spacing.pill),
      ),
      child: Padding(
        padding: EdgeInsets.all(scale(4)),
        child: expanded && !even
            ? LayoutBuilder(
                builder: (context, constraints) => _Segments(
                  this,
                  padding: padding,
                  width: constraints.maxWidth,
                ),
              )
            : _Segments(this, padding: padding),
      ),
    );
  }
}

class const _Segments<T extends Object>(
  final CompanionSegmented<T> all, {
  required final double padding,

  /// What they share by how long their words are. Null when they do not.
  final double? width,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final CompanionSegmented(:segments, :expanded, :even, :onSelected) = all;
    // Measured only where the widths depend on them.
    late final widths = [
      for (final word in segments.values)
        CompanionSegment.widthOf(context, word, padding: padding),
    ];
    final rest = switch (width) {
      final width? =>
        math.max(0, width - widths.reduce((sum, width) => sum + width)) /
            widths.length,
      null => 0,
    };
    return Row(
      mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        for (final (index, MapEntry(key: value, value: word))
            in segments.entries.indexed)
          Flexible(
            fit: expanded ? FlexFit.tight : FlexFit.loose,
            // Where they do not fit, all of them get narrower alike, and not
            // only the longest.
            flex: expanded && even ? 1 : (widths[index] + rest).ceil(),
            child: CompanionSegment(
              word: word,
              isChosen: value == all.selected,
              padding: padding,
              onTap: onSelected == null ? null : () => onSelected(value),
            ),
          ),
      ],
    );
  }
}

/// One choice of a [CompanionSegmented], or of several that wrap.
class CompanionSegment extends StatelessWidget {
  /// Creates a [CompanionSegment].
  const new({
    required this.word,
    required this.isChosen,
    required this.padding,
    required this.onTap,
    this.isToggle = false,
    super.key,
  });

  /// What it says.
  final String word;

  /// Whether it is chosen.
  final bool isChosen;

  /// The room at each side of [word].
  final double padding;

  /// What a tap does. Null when it cannot be used now.
  final VoidCallback? onTap;

  /// Whether the others stay as they are when it is tapped.
  final bool isToggle;

  static TextStyle _styleOf(BuildContext context) =>
      context.type.button.copyWith(fontSize: context.scale(15));

  /// How wide one with that [word] and [padding] is.
  static double widthOf(
    BuildContext context,
    String word, {
    required double padding,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: word,
        style: DefaultTextStyle.of(context).style.merge(_styleOf(context)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width + 2 * padding;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return CompanionTap(
      onTap: onTap,
      selected: isToggle ? null : isChosen,
      toggled: isToggle ? isChosen : null,
      radius: context.spacing.pill,
      ground: isChosen ? colors.ink : Colors.transparent,
      minSize: Size.square(context.scale(44)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: padding),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              word,
              maxLines: 1,
              style: _styleOf(context)
                  .copyWith(color: isChosen ? colors.onInk : colors.sub),
            ),
          ),
        ),
      ),
    );
  }
}
