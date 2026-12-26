import 'package:companion/edit/checks/edit_checks.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How much is to check, always in reach, and the way there and back.
class const CheckButton({
  /// Whether there is room for more than the number.
  required final bool hasWords,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final (hasLoops, count, isShown) = context
        .select<EditCubit, (bool, int, bool)>((cubit) {
          final ready = cubit.state as EditReady;
          return (
            ready.hasLoops,
            checksOf(ready).length,
            ready.layout == EditLayout.loops && ready.pick == null,
          );
        });
    if (!hasLoops) return const SizedBox.shrink();
    final words = switch (count) {
      0 => hasWords ? l10n.editTidy : null,
      _ => hasWords ? l10n.editToCheck(count) : '$count',
    };
    return CompanionTap(
      onTap: context.read<EditCubit>().look,
      label: count == 0 ? l10n.editNothingToCheck : l10n.editToCheck(count),
      selected: isShown,
      radius: context.isWide ? context.spacing.pill : scale(14),
      ground: isShown ? colors.raised : Colors.transparent,
      minSize: Size(scale(52), scale(context.isWide ? 52 : 48)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(hasWords ? 16 : 12)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: scale(9),
          children: [
            SizedBox.square(
              dimension: scale(9),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: count == 0 ? colors.on : colors.attention,
                ),
              ),
            ),
            if (words != null)
              Text(
                words,
                maxLines: 1,
                style: context.type.button.copyWith(
                  color: isShown ? colors.ink : colors.label,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
