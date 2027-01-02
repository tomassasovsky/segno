import 'dart:async';
import 'dart:math' as math;

import 'package:companion/edit/beat/beat_dialog.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/edit_playhead.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/grid/wave_painter.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// A square for each track in each time round the loop, under the names of the
/// parts.
class const EditGrid({
  /// How much wider it is than when all of it shows.
  required final double zoom,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => TrackRows(
    corner: const _Tempo(),
    builder: (context, rowHeight) => LayoutBuilder(
      builder: (context, constraints) => _Columns(
        width: constraints.maxWidth,
        rowHeight: rowHeight,
        zoom: zoom,
      ),
    ),
  );
}

/// How the loops are read. It opens what changes that.
class const _Tempo() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final wide = context.isWide;
    final (bpm, signature) = context.select<EditCubit, (int, String)>((cubit) {
      final edit = (cubit.state as EditReady).edit;
      return (edit.bpm!.round(), '${edit.beats}/${edit.beatUnit}');
    });
    return CompanionTap(
      onTap: () => unawaited(showBeatDialog(context)),
      label: l10n.editBeatLabel(bpm, signature),
      radius: scale(10),
      ground: context.colors.card,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(wide ? 12 : 6)),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.tempo(bpm),
                style: context.type.button.copyWith(
                  height: 1.15,
                  fontSize: scale(wide ? 15 : 13),
                ),
              ),
              Text(
                signature,
                style: context.type.caption.copyWith(
                  height: 1.25,
                  color: context.colors.dim,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The columns that show, of all that there are: a long take has hundreds.
class const _Columns({
  required final double width,
  required final double rowHeight,
  required final double zoom,
}) extends StatefulWidget {
  @override
  State<_Columns> createState() => _ColumnsState();
}

class _ColumnsState extends State<_Columns> {
  /// Between two columns of a part, and between two parts.
  static const double _gap = 3;
  static const double _partGap = 6;

  final ScrollController _scroll = ScrollController();

  /// The first and the last one that show.
  (int, int) _shown = (0, 0);
  double _columnWidth = 1;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  (int, int) _shownAt(double offset) =>
      (offset ~/ _columnWidth, (offset + widget.width) ~/ _columnWidth);

  void _onScroll() {
    if (_shownAt(_scroll.offset) != _shown) setState(() {});
  }

  /// Keeps the music in sight while it plays on. A finger that scrolls goes
  /// first, and a part of it over and over stays where it is.
  void _follow(BuildContext context, double column) {
    if (!_scroll.hasClients) return;
    final EditReady(:isPlaying, :loop, :edit) =
        context.read<EditCubit>().state as EditReady;
    final isPart = loop != null && loop.to - loop.from < edit.columns.length;
    final position = _scroll.position;
    if (!isPlaying || isPart || position.isScrollingNotifier.value) return;
    final x = column * _columnWidth;
    if (x >= position.pixels && x <= position.pixels + widget.width - 30) {
      return;
    }
    _scroll.jumpTo(
      (x - 40).clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = context.select<EditCubit, EditReady>(
      (cubit) => cubit.state as EditReady,
    );
    final EditReady(:edit, :pick, :scope) = ready;
    final pickedPart = pick is PartPick ? edit.partAt(pick.column) : null;
    final square = pick is SquarePick ? pick.square : null;
    final linked = square == null
        ? const <int>{}
        : edit.columnsIn(square, scope).toSet();
    final count = edit.columns.length;
    _columnWidth =
        math.max<double>(
          context.isWide ? 58 : 52,
          (widget.width + _partGap) / count,
        ) *
        widget.zoom;
    final contentWidth = math.max(
      widget.width,
      count * _columnWidth - _partGap,
    );
    // Less wide than before, it is moved back without a word to its listeners.
    final offset = _scroll.hasClients
        ? _scroll.offset.clamp(0.0, contentWidth - widget.width)
        : 0.0;
    final (first, last) = _shown = _shownAt(offset);
    final head = TrackRows.headHeight(context);
    return BlocListener<PlayheadCubit, double>(
      listener: _follow,
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: contentWidth,
          child: Stack(
            children: [
              for (final part in edit.parts)
                if (part.from <= last && part.to > first) ...[
                  // The name of a long part stays in sight.
                  if (math.max(part.from, first) case final from)
                    Positioned(
                      key: ValueKey('part-${part.from}'),
                      left: from * _columnWidth,
                      top: 0,
                      width: (part.to - from) * _columnWidth - _partGap,
                      height: head,
                      child: _PartHead(
                        part: part,
                        edit: edit,
                        isPicked: part == pickedPart,
                      ),
                    ),
                  for (
                    var column = math.max(part.from, first);
                    column < math.min(part.to, last + 1);
                    column++
                  )
                    for (var track = 0; track < edit.tracks.length; track++)
                      Positioned(
                        key: ValueKey((column, track)),
                        left: column * _columnWidth,
                        top:
                            head +
                            TrackRows.gap +
                            track * (widget.rowHeight + TrackRows.gap),
                        width:
                            _columnWidth -
                            (column == part.to - 1 ? _partGap : _gap),
                        height: widget.rowHeight,
                        child: _Square(
                          ready: ready,
                          square: (column: column, track: track),
                          part: part,
                          isPicked: square == (column: column, track: track),
                          isLinked:
                              square?.track == track && linked.contains(column),
                        ),
                      ),
                ],
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: count * _columnWidth,
                child: EditPlayhead(at: (column) => column / count),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class const _PartHead({
  required final EditPart part,
  required final TakeEdit edit,
  required final bool isPicked,
}) extends StatelessWidget {
  /// The loops that come in with this part, or else those that go out.
  String _change() {
    final (:added, :removed) = edit.changeAt(part.from);
    String names(List<EditTrack> tracks) =>
        tracks.map((track) => track.name).join(', ');
    if (added.isNotEmpty) return '+ ${names(added)}';
    return removed.isEmpty ? '' : '− ${names(removed)}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scale = context.scale;
    // A letter does not say much. A name does.
    final change = part.name.length < 2 ? _change() : '';
    return CompanionTap(
      onTap: () => context.read<EditCubit>().tapPart(part.from),
      label: [
        partText(context.l10n, part),
        if (change.isNotEmpty) change,
      ].join(', '),
      selected: isPicked,
      radius: scale(9),
      ground: isPicked ? colors.ink : Colors.transparent,
      minSize: Size.zero,
      child: Padding(
        // To its end, as a part can be one narrow column.
        padding: EdgeInsets.only(left: scale(context.isWide ? 10 : 6)),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (part.label.isNotEmpty)
              Text(
                part.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.button.copyWith(
                  height: 1.15,
                  fontSize: scale(15),
                  color: isPicked ? colors.onInk : colors.label,
                ),
              ),
            if (change.isNotEmpty)
              Text(
                change,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.caption.copyWith(
                  height: 1.25,
                  color: isPicked ? colors.onInk : colors.sub,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One track in one time round. It is on a layer of its own, so a change draws
/// only the squares that look different.
class const _Square({
  required final EditReady ready,
  required final EditSquare square,
  required final EditPart part,
  required final bool isPicked,

  /// Whether a change of the picked one reaches it.
  required final bool isLinked,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final edit = ready.edit;
    final (:column, :track) = square;
    final EditTrack(:name, :isLive) = edit.tracks[track];
    final picture = ready.pictureOf(square);
    // What nobody played has no square of its own among what was played live.
    final isBlank = isLive && ready.isBlank(square);
    final isOn = edit.columns[column].cells[track].on && !isBlank;
    final color = trackColor(context, edit, track);
    final wave = isPicked
        ? colors.onInk
        : !isHeard(edit, track)
        ? colors.muted
        : isLinked
        ? Colors.white
        : color;
    return RepaintBoundary(
      child: CompanionTap(
        onTap: () => context.read<EditCubit>().tapSquare(square),
        label: context.l10n.editCell(
          name,
          partText(context.l10n, part),
          column - part.from + 1,
        ),
        selected: isPicked,
        toggled: isOn,
        radius: context.spacing.squareCorner,
        minSize: Size.zero,
        ground: isPicked
            ? color
            : isBlank
            ? Colors.transparent
            : !isOn
            ? colors.emptySquare
            : isLinked
            ? colors.linkedSquare(color)
            : colors.square(color),
        child: CustomPaint(
          size: Size.infinite,
          painter: WavePainter(
            wave: picture == null || !isOn
                ? null
                : EditWave.of(edit, square, picture),
            // It still sounds as before.
            color: ready.isComing(square) ? wave.withValues(alpha: .42) : wave,
          ),
        ),
      ),
    );
  }
}
