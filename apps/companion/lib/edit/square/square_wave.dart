import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/edit_playhead.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/grid/wave_painter.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The picked square, large, with its bars to pick one of.
class const SquareWave({
  required final EditReady ready,
  required final SquarePick pick,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final edit = ready.edit;
    final SquarePick(:square, bar: picked) = pick;
    final (column: index, :track) = square;
    final column = edit.columns[index];
    final cell = column.cells[track];
    final picture = ready.pictureOf(square);
    return ClipRRect(
      borderRadius: BorderRadius.circular(context.spacing.tileCorner),
      child: ColoredBox(
        color: context.colors.well,
        child: Stack(
          children: [
            if (column.roundLength != null && cell.on)
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (bar, (:from, :to))
                      in column.barsOf(edit.barsIn(square)).indexed)
                    Expanded(
                      flex: to - from,
                      child: _Bar(
                        bar: bar,
                        source: cell.barMap?[bar] ?? bar,
                        isPicked: bar == picked,
                        isNarrow: edit.barsIn(square) > 4,
                      ),
                    ),
                ],
              ),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: WavePainter(
                      wave: picture == null
                          ? null
                          : EditWave.of(edit, square, picture),
                      color: trackColor(context, edit, track),
                      step: 4,
                      thickness: 2.6,
                      padding: const EdgeInsets.fromLTRB(2, 6, 2, 28),
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: EditPlayhead(
                at: (column) => column >= index && column < index + 1
                    ? column - index
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class const _Bar({
  required final int bar,

  /// The bar that sounds here, or [EditCell.silentBar].
  required final int source,
  required final bool isPicked,

  /// Whether there is no room for words.
  required final bool isNarrow,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final isSilent = source == EditCell.silentBar;
    final words = isSilent
        ? l10n.editBarSilent
        : source != bar
        ? l10n.editBarAgain(source + 1)
        : '';
    final short = isSilent
        ? '–'
        : source != bar
        ? '= ${source + 1}'
        : '${bar + 1}';
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          left: bar == 0 ? BorderSide.none : BorderSide(color: colors.pressed),
        ),
      ),
      child: CompanionTap(
        onTap: () => context.read<EditCubit>().tapBar(bar),
        label: [l10n.editBar(bar + 1), if (words.isNotEmpty) words].join(', '),
        selected: isPicked,
        radius: 0,
        minSize: Size.zero,
        ground: isPicked ? colors.pressed : Colors.transparent,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.only(bottom: context.scale(5)),
            child: Text(
              isNarrow || words.isEmpty ? short : words,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.caption.copyWith(
                color: isPicked ? colors.ink : colors.sub,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
