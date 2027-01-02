import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_segmented.dart';
import 'package:material_ui/material_ui.dart';

/// Choices on a card that take as many rows as their words need. Each row is
/// as wide as the card.
class CompanionChoices<T extends Object> extends StatelessWidget {
  /// Creates a [CompanionChoices].
  const new({
    required this.choices,
    required this.chosen,
    required this.onTap,
    this.areToggles = false,
    super.key,
  });

  /// The choices, each with its word.
  final Map<T, String> choices;

  /// The chosen ones.
  final Set<T> chosen;

  /// Called with the one that was tapped.
  final ValueChanged<T> onTap;

  /// Whether each is on or off by itself, and not one of them alone.
  final bool areToggles;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final around = scale(4);
    final padding = scale(context.isWide ? 14 : 10);
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxWidth - 2 * around;
        final rows = <List<({T value, String word, double width})>>[];
        var left = 0.0;
        for (final MapEntry(key: value, value: word) in choices.entries) {
          final width = CompanionSegment.widthOf(
            context,
            word,
            padding: padding,
          );
          if (rows.isEmpty || width > left) {
            rows.add([]);
            left = room;
          }
          rows.last.add((value: value, word: word, width: width));
          left -= width;
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            color: context.colors.well,
            borderRadius: BorderRadius.circular(
              rows.length > 1 ? scale(26) : context.spacing.pill,
            ),
          ),
          child: Padding(
            padding: EdgeInsets.all(around),
            child: Column(
              children: [
                for (final row in rows)
                  Row(
                    children: [
                      for (final (:value, :word, :width) in row)
                        Expanded(
                          flex: width.ceil(),
                          child: CompanionSegment(
                            word: word,
                            isChosen: chosen.contains(value),
                            isToggle: areToggles,
                            padding: padding,
                            onTap: () => onTap(value),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
