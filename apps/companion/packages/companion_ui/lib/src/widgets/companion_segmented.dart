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
    this.onCard = false,
    super.key,
  });

  /// The choices, each with its word.
  final Map<T, String> segments;

  /// The chosen one.
  final T selected;

  /// Called with the one that was tapped.
  final ValueChanged<T> onSelected;

  /// Whether it takes the whole width, shared equally.
  final bool expanded;

  /// Whether it lies on a card, whose colour it has everywhere else.
  final bool onCard;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: onCard ? colors.well : colors.card,
        borderRadius: BorderRadius.circular(context.spacing.pill),
      ),
      child: Padding(
        padding: EdgeInsets.all(scale(4)),
        child: Row(
          mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
          children: [
            for (final MapEntry(key: value, value: word) in segments.entries)
              Flexible(
                fit: expanded ? FlexFit.tight : FlexFit.loose,
                child: CompanionTap(
                  onTap: () => onSelected(value),
                  selected: value == selected,
                  radius: context.spacing.pill,
                  ground: value == selected ? colors.ink : Colors.transparent,
                  minSize: Size.square(scale(44)),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: scale(expanded ? 6 : 16),
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          word,
                          maxLines: 1,
                          style: context.type.button.copyWith(
                            fontSize: scale(15),
                            color: value == selected
                                ? colors.onInk
                                : colors.sub,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
