import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/edit_playhead.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/grid/trim.dart';
import 'package:companion/edit/grid/wave_painter.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// A take without loops: its tracks along the time, and what is kept of it.
class const TimeRuler({
  /// How much wider it is than when all of it shows.
  required final double zoom,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => TrackRows(
    corner: null,
    tallest: 200,
    builder: (context, rowHeight) => LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: constraints.maxWidth * zoom,
          child: _Ruler(
            width: constraints.maxWidth * zoom,
            rowHeight: rowHeight,
          ),
        ),
      ),
    ),
  );
}

class const _Ruler({
  required final double width,
  required final double rowHeight,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final ready = context.select<EditCubit, EditReady>(
      (cubit) => cubit.state as EditReady,
    );
    final edit = ready.edit;
    final (:from, :to) = edit.kept;
    final head = TrackRows.headHeight(context);
    String timeAt(double place) =>
        framesText(edit, (place * edit.frames).round());

    return Stack(
      children: [
        _Times(width: width, seconds: edit.frames / edit.sampleRate),
        for (var track = 0; track < edit.tracks.length; track++)
          Positioned(
            left: 0,
            right: 0,
            top: head + TrackRows.gap + track * (rowHeight + TrackRows.gap),
            height: rowHeight,
            child: _TrackLine(ready: ready, track: track),
          ),
        if (from > 0) _TrimmedAway(left: 0, width: from / edit.frames * width),
        if (to < edit.frames)
          _TrimmedAway(
            left: to / edit.frames * width,
            width: (1 - to / edit.frames) * width,
          ),
        Positioned.fill(
          child: EditPlayhead(
            at: (column) =>
                (from + column.clamp(0, 1) * (to - from)) / edit.frames,
          ),
        ),
        _TrimEnd(
          value: from / edit.frames,
          isStart: true,
          label: l10n.takesStartsAt,
          textAt: timeAt,
          onChanged: (place) => cubit.turn(
            (edit) => edit.beginsAt((place * edit.frames).round()),
          ),
          onEnd: cubit.release,
        ),
        _TrimEnd(
          value: to / edit.frames,
          isStart: false,
          label: l10n.takesEndsAt,
          textAt: timeAt,
          onChanged: (place) =>
              cubit.turn((edit) => edit.endsAt((place * edit.frames).round())),
          onEnd: cubit.release,
        ),
      ],
    );
  }
}

/// The time at even distances, as many as there is room for.
class const _Times({required final double width, required final double seconds})
    extends StatelessWidget {
  static const List<int> _steps = [1, 5, 10, 15, 30, 60, 120, 300, 600, 1800];

  @override
  Widget build(BuildContext context) {
    final least = MediaQuery.textScalerOf(context).scale(context.scale(64));
    final step = _steps.firstWhere(
      (step) => step / seconds * width >= least,
      orElse: () => _steps.last,
    );
    return ExcludeSemantics(
      child: SizedBox(
        height: TrackRows.headHeight(context),
        child: Stack(
          children: [
            for (var time = 0; time < seconds; time += step)
              Positioned(
                left: time / seconds * width,
                top: 0,
                bottom: 0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(color: context.colors.rail),
                    ),
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(left: context.scale(6)),
                    child: Text(
                      timeText(time.toDouble()),
                      style: context.type.caption.copyWith(
                        color: context.colors.sub,
                        fontFeatures: const [FontFeature.tabularFigures()],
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

/// All that was recorded of one track.
class const _TrackLine({
  required final EditReady ready,
  required final int track,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final edit = ready.edit;
    final color = trackColor(context, edit, track);
    final picture = ready.pictureOf((column: 0, track: track));
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.colors.square(color),
          borderRadius: BorderRadius.circular(context.spacing.squareCorner),
        ),
        child: CustomPaint(
          size: Size.infinite,
          painter: WavePainter(
            wave: picture == null
                ? null
                : EditWave(
                    picture: picture,
                    cell: const EditCell(on: true, from: 0),
                    length: edit.frames,
                    late: edit.tracks[track].late,
                  ),
            color: isHeard(edit, track) ? color : context.colors.muted,
            padding: const EdgeInsets.symmetric(vertical: 5),
          ),
        ),
      ),
    );
  }
}

/// Over what is not in the edit any more.
class const _TrimmedAway({
  required final double left,
  required final double width,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Positioned(
    left: left,
    width: width,
    top: 0,
    bottom: 0,
    child: ColoredBox(color: context.colors.well.withValues(alpha: .82)),
  );
}

/// The line at an end of what is kept, with a grip on the inside of it.
class const _TrimEnd({
  /// Where it is, 0 to 1 over the whole take.
  required final double value,
  required final bool isStart,
  required final String label,
  required final String Function(double value) textAt,
  required final ValueChanged<double> onChanged,
  required final VoidCallback onEnd,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Positioned.fill(
    // The drag is as wide as the take, so that the line goes with the finger.
    // Only the grip can be touched.
    child: ClipRect(
      clipper: _GripClipper(value: value, isStart: isStart),
      child: CompanionDrag(
        axis: Axis.horizontal,
        value: value,
        label: label,
        text: textAt(value),
        textAt: textAt,
        onChanged: onChanged,
        onEnd: onEnd,
        builder: (context, {required held}) =>
            _Grip(value: value, isStart: isStart, isHeld: held),
      ),
    ),
  );
}

class const _GripClipper({
  required final double value,
  required final bool isStart,
}) extends CustomClipper<Rect> {
  @override
  Rect getClip(Size size) => Rect.fromLTWH(
    value * size.width - (isStart ? 0 : 44),
    0,
    44,
    size.height,
  );

  @override
  bool shouldReclip(_GripClipper oldClipper) =>
      value != oldClipper.value || isStart != oldClipper.isStart;
}

class const _Grip({
  required final double value,
  required final bool isStart,
  required final bool isHeld,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // The ring of the keyboard goes around all of the drag, out of sight.
    final color = isHeld || Focus.of(context).hasPrimaryFocus
        ? context.colors.focus
        : context.colors.ink;
    const round = Radius.circular(8);
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        children: [
          Positioned(
            left: value * constraints.maxWidth - (isStart ? 0 : 8),
            width: 8,
            top: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                borderRadius: isStart
                    ? const BorderRadius.horizontal(left: round)
                    : const BorderRadius.horizontal(right: round),
              ),
              child: Center(
                child: SizedBox(
                  width: 2,
                  height: 20,
                  child: ColoredBox(color: context.colors.onInk),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
