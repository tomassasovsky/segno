import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';

/// Some choices in rows of [columns], of which one is chosen.
class const BeatChoices<T extends Object>({
  required final Map<T, String> choices,
  required final T? selected,

  /// Called with the one that was tapped. Null when none can be chosen now.
  required final ValueChanged<T>? onSelected,
  required final int columns,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final entries = [...choices.entries];
    return Column(
      spacing: context.spacing.gap,
      children: [
        for (var first = 0; first < entries.length; first += columns)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: context.spacing.gap,
              children: [
                for (var index = first; index < first + columns; index++)
                  Expanded(
                    child: index < entries.length
                        ? CompanionTap(
                            onTap: onSelected == null
                                ? null
                                : () => onSelected!(entries[index].key),
                            selected: entries[index].key == selected,
                            radius: context.spacing.tileCorner,
                            ground: entries[index].key == selected
                                ? colors.ink
                                : colors.raised,
                            minSize: Size(44, scale(context.isWide ? 64 : 54)),
                            child: Center(
                              heightFactor: 1,
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(
                                  entries[index].value,
                                  textAlign: TextAlign.center,
                                  style: context.type.button.copyWith(
                                    fontSize: scale(context.isWide ? 16 : 15),
                                    color: entries[index].key == selected
                                        ? colors.onInk
                                        : colors.ink,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
