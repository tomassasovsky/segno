import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/download_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Captions on the chosen row, which is white.
const Color _onInkDim = Color(0xFF6B6B75);

/// A take in the list, and its star.
class const TakeRow({
  required final Take take,
  required final bool isSelected,
  required final DateTime now,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final isComing = context.select<DownloadCubit, bool>(
      (cubit) => cubit.state.isComing(take.id),
    );
    final status = takeStatus(l10n, take, isComing: isComing);
    final corner = context.spacing.tileCorner;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isSelected ? colors.ink : null,
        borderRadius: BorderRadius.circular(corner),
      ),
      child: Row(
        children: [
          Expanded(
            child: CompanionTap(
              onTap: () => context.read<TakesCubit>().open(take),
              selected: context.isWide ? isSelected : null,
              radius: corner,
              minSize: Size(44, scale(68)),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: scale(10),
                  vertical: scale(10),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      take.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.name.copyWith(
                        color: isSelected ? colors.onInk : colors.ink,
                      ),
                    ),
                    Text(
                      [takeFacts(l10n, take, now: now), ?status].join(' · '),
                      style: context.type.small.copyWith(
                        color: isSelected ? _onInkDim : colors.dim,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          CompanionTap(
            onTap: () => context.read<TakesCubit>().toggleKept(take),
            label: l10n.takesKeep(take.name),
            toggled: take.isKept,
            radius: corner,
            minSize: Size(scale(48), scale(68)),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: CompanionIcon(
                take.isKept ? CompanionIcons.starred : CompanionIcons.star,
                size: scale(21),
                color: isSelected
                    ? _onInkDim
                    : take.isKept
                    ? colors.attention
                    : colors.dim,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
