import 'dart:math' as math;

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/pedals/edit_pedals.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion/edit/pedals/view/coming_ring.dart';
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
}) extends StatefulWidget {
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
  State<TrackRows> createState() => _TrackRowsState();
}

class _TrackRowsState extends State<TrackRows> {
  final ScrollController _scroll = ScrollController();

  /// Where a row is, and how much of them all shows.
  double _rowHeight = 0;
  double _head = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the picked track in sight once its dock has its height.
  void _keepInSight(int track) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final position = _scroll.position;
        final top = _head + track * (_rowHeight + TrackRows.gap);
        final bottom = top + TrackRows.gap + _rowHeight;
        final offset = position.pixels;
        if (bottom > offset + position.viewportDimension) {
          _scroll.jumpTo(
            (bottom - position.viewportDimension).clamp(
              0,
              position.maxScrollExtent,
            ),
          );
        } else if (top < offset) {
          _scroll.jumpTo(top);
        }
      });

  @override
  Widget build(BuildContext context) {
    const gap = TrackRows.gap;
    final TrackRows(:corner, :builder, :tallest) = widget;
    final edit = context.select<EditCubit, TakeEdit>(
      (cubit) => (cubit.state as EditReady).edit,
    );
    final head = _head = TrackRows.headHeight(context);
    final count = edit.tracks.length;
    final least = context.isWide
        ? math.max<double>(
            44,
            MediaQuery.textScalerOf(context).scale(context.scale(36)),
          )
        : 44.0;
    return BlocListener<EditCubit, EditState>(
      listenWhen: (before, now) => _pickOf(before) != _pickOf(now),
      listener: (context, state) {
        if (_pickOf(state)?.$1 case final track?) _keepInSight(track);
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final rowHeight = _rowHeight =
              ((constraints.maxHeight - head) / count - gap).clamp(
                least,
                math.max<double>(tallest, least),
              );
          return SingleChildScrollView(
            controller: _scroll,
            child: SizedBox(
              height: head + count * (rowHeight + gap),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: TrackRows.labelWidth(context),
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
      ),
    );
  }

  /// The picked track, and whether its pedals show.
  static (int, bool)? _pickOf(EditState state) => switch (state) {
    EditReady(pick: TrackPick(:final track), :final isPedalsOpen) => (
      track,
      isPedalsOpen,
    ),
    _ => null,
  };
}

class const _TrackLabel({required final int track}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final (edit, isPicked, isChanged, coming) = context
        .select<EditCubit, (TakeEdit, bool, bool, ComingSound?)>((cubit) {
          final EditReady(:edit, :pick, :pedals) = cubit.state as EditReady;
          return (
            edit,
            pick is TrackPick && pick.track == track,
            pedals.known.isChanged(edit.tracks[track]),
            pedals.coming[track],
          );
        });
    final EditTrack(:name, :muted, :alone, :isLive) = edit.tracks[track];
    final color = isHeard(edit, track)
        ? trackColor(context, edit, track)
        : colors.noTrack;
    final ink = isPicked ? colors.onInk : color;
    final mixed = muted
        ? l10n.trackMuted
        : alone
        ? l10n.editAlone
        : null;
    final sounds = coming != null
        ? coming.isWaiting
              ? l10n.editPedalsWaiting
              : l10n.editPedalsSoon
        : isChanged
        ? l10n.editPedalsChanged
        : null;
    final caption =
        mixed ?? sounds ?? (isLive ? l10n.editTrackLive : l10n.editTrackLoop);
    return CompanionTap(
      onTap: () => context.read<EditCubit>().tapTrack(track),
      // There is room to show one of them only.
      label: [
        name,
        if (mixed != null) ...[mixed, ?sounds] else caption,
      ].join(', '),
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
            Row(
              children: [
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.button.copyWith(
                      height: 1.15,
                      fontSize: context.isWide ? null : scale(14),
                      color: ink,
                    ),
                  ),
                ),
                if (coming != null)
                  ComingRing(
                    progress: coming.isWaiting ? null : coming.progress,
                    color: ink,
                  )
                else if (isChanged)
                  CompanionIcon(
                    CompanionIcons.sounds,
                    size: scale(17),
                    color: ink,
                    stroke: 2.2,
                  ),
              ],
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
