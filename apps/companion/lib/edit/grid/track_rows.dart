import 'dart:math' as math;

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The colour of the track at [track] of [edit]: a loop has the one that it has
/// on the console, and what was played live has those after them.
Color trackColor(BuildContext context, TakeEdit edit, int track) {
  final channels = edit.tracks.map((track) => track.channel).nonNulls;
  final before = edit.tracks.take(track).where((track) => track.isLive).length;
  return context.colors.track(
    edit.tracks[track].channel ?? channels.fold(-1, math.max<int>) + 1 + before,
  );
}

/// The names of the tracks at the left, and a row for each beside them. All of
/// it scrolls when there is no room for every row.
class const TrackRows({
  /// Above the names.
  required final Widget? corner,

  /// Builds what is beside the names. The rows begin under [headHeight], one
  /// each `rowHeight` and [gap].
  required final Widget Function(BuildContext context, double rowHeight)
  builder,

  /// How high a row gets when there are few.
  final double tallest = 110,
  super.key,
}) extends StatelessWidget {
  /// Between two rows.
  static const double gap = 5;

  /// The height above the rows.
  static double headHeight(BuildContext context) => math.max(
    context.scale(46),
    // Two lines.
    MediaQuery.textScalerOf(context).scale(context.scale(36)),
  );

  /// How wide the names are.
  static double labelWidth(BuildContext context) =>
      context.scale(context.isWide ? 142 : 80);

  @override
  Widget build(BuildContext context) {
    final edit = context.select<EditCubit, TakeEdit>(
      (cubit) => (cubit.state as EditReady).edit,
    );
    final head = headHeight(context);
    final count = edit.tracks.length;
    final least = context.isWide
        ? math.max<double>(
            44,
            MediaQuery.textScalerOf(context).scale(context.scale(36)),
          )
        : 44.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final rowHeight = ((constraints.maxHeight - head) / count - gap).clamp(
          least,
          math.max<double>(tallest, least),
        );
        return SingleChildScrollView(
          child: SizedBox(
            height: head + count * (rowHeight + gap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: labelWidth(context),
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: context.scale(context.isWide ? 10 : 4),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: head, child: corner),
                        for (var track = 0; track < count; track++)
                          Padding(
                            padding: const EdgeInsets.only(top: gap),
                            child: SizedBox(
                              height: rowHeight,
                              child: _TrackLabel(track: track),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(child: builder(context, rowHeight)),
              ],
            ),
          ),
        );
      },
    );
  }
}

class const _TrackLabel({required final int track}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final (edit, isPicked) = context.select<EditCubit, (TakeEdit, bool)>((
      cubit,
    ) {
      final EditReady(:edit, :pick) = cubit.state as EditReady;
      return (edit, pick is TrackPick && pick.track == track);
    });
    final EditTrack(:name, :muted, :alone, :isLive) = edit.tracks[track];
    final color = isHeard(edit, track)
        ? trackColor(context, edit, track)
        : colors.noTrack;
    final caption = muted
        ? l10n.trackMuted
        : alone
        ? l10n.editAlone
        : isLive
        ? l10n.editTrackLive
        : l10n.editTrackLoop;
    return CompanionTap(
      onTap: () => context.read<EditCubit>().tapTrack(track),
      label: '$name, $caption',
      selected: isPicked,
      radius: scale(10),
      ground: isPicked ? color : Colors.transparent,
      minSize: Size.zero,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(context.isWide ? 12 : 8),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.button.copyWith(
                height: 1.15,
                fontSize: context.isWide ? null : scale(14),
                color: isPicked ? colors.onInk : color,
              ),
            ),
            if (context.isWide)
              Text(
                caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.caption.copyWith(
                  height: 1.25,
                  color: isPicked ? colors.onInk : colors.dim,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
