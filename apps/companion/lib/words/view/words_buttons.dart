import 'package:companion/l10n/l10n.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion/words/view/words_keys.dart';
import 'package:companion/words/view/words_view.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Starts and stops the words and goes to the next part, and makes the words
/// larger or smaller.
class const WordsButtons({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final words = context.read<WordsCubit>();
    final (isByHand, isOn, isStaying, isCounting, canStart) = context
        .select<WordsCubit, (bool, bool, bool, bool, bool)>((cubit) {
          final state = cubit.state;
          return (
            state.isByHand,
            state.place.isOn,
            state.place.isStaying,
            state.isCounting || state.isPlaying,
            state.canStart,
          );
        });
    final (canShrink, canGrow) = context.select<WordsCubit, (bool, bool)>(
      (cubit) => (
        cubit.state.size > WordsState.minSize,
        cubit.state.size < WordsState.maxSize,
      ),
    );
    final next = _WordsButton(
      label: l10n.wordsNextPart,
      icon: CompanionIcons.next,
      onPressed: () => goToNextPart(context),
    );
    final buttons = [
      if (isByHand)
        next
      else if (isOn) ...[
        _WordsButton(
          label: l10n.wordsStay,
          icon: CompanionIcons.repeat,
          on: isStaying,
          onPressed: words.toggleStay,
        ),
        next,
        _WordsButton(label: l10n.wordsStop, onPressed: words.stop),
      ] else
        _WordsButton(
          label: isCounting ? l10n.wordsFollow : l10n.wordsStart,
          icon: CompanionIcons.play,
          isMain: true,
          onPressed: canStart ? words.start : null,
        ),
    ];
    final sizes = [
      _WordsButton(
        label: l10n.wordsSmaller,
        sign: 'A−',
        onPressed: canShrink ? words.smaller : null,
      ),
      _WordsButton(
        label: l10n.wordsBigger,
        sign: 'A+',
        onPressed: canGrow ? words.bigger : null,
      ),
    ];
    if (context.isWide) {
      return Padding(
        padding: EdgeInsets.only(top: context.scale(8)),
        child: Row(
          spacing: context.scale(10),
          children: [
            // The buttons take what they need, and shrink before they leave
            // the screen.
            Expanded(
              child: Row(
                spacing: context.scale(10),
                children: [
                  for (final button in buttons) Flexible(child: button),
                ],
              ),
            ),
            ...sizes,
          ],
        ),
      );
    }
    // Large text needs the whole width for its words.
    final isLarge = MediaQuery.textScalerOf(context).scale(15) > 17;
    final row = [for (final button in buttons) Expanded(child: button)];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: isLarge
          ? Column(
              spacing: 6,
              children: [
                Row(spacing: 6, children: row),
                Row(
                  spacing: 6,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: sizes,
                ),
              ],
            )
          : Row(spacing: 6, children: [...row, ...sizes]),
    );
  }
}

class const _WordsButton({
  required final String label,
  required final VoidCallback? onPressed,
  final CompanionIcons? icon,

  /// What shows in place of the [label], which a screen reader says.
  final String? sign,
  final bool? on,

  /// Whether it is the one thing to do here.
  final bool isMain = false,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    final isTight =
        isWordsTight(context) ||
        MediaQuery.textScalerOf(context).scale(1) > 1.1;
    final icon = isTight ? null : this.icon;
    final filled = isMain || (on ?? false);
    final color = filled ? colors.onInk : colors.label;
    return CompanionTap(
      onTap: onPressed,
      label: sign == null ? null : label,
      toggled: on,
      ground: filled ? colors.ink : Colors.transparent,
      radius: scale(
        !wide
            ? 16
            : isMain
            ? 30
            : 20,
      ),
      minSize: wide
          ? Size(scale(isMain ? 118 : 72), scale(72))
          : const Size(46, 58),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(
            !wide
                ? 1
                : isTight
                ? 14
                : 28,
          ),
          vertical: 4,
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: scale(9),
            children: [
              if (icon != null)
                CompanionIcon(icon, size: scale(20), color: color, stroke: 2.2),
              Flexible(
                child: Text(
                  sign ?? label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.button.copyWith(
                    color: color,
                    height: wide ? null : 1.2,
                    fontSize: !wide
                        ? 15
                        : isTight
                        ? 18
                        : scale(isMain ? 17 : 20),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
