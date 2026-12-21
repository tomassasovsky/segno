import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/model/notice.dart';
import 'package:segno/notices/notice_types.dart';
import 'package:segno/notices/view/notice_glyph.dart';
import 'package:segno/notices/view/notice_palette.dart';
import 'package:segno/notices/view/select_notices.dart';
import 'package:segno/notices/view/stage_band_notice.dart';
import 'package:segno/theme/theme.dart';

/// The ring colour of [channel]'s card while a message it caused is up, or
/// null when there is none (#1562): the Wave view's rows and the Mixer's
/// strips, which keep their own ring until their parts redraw them. The
/// Track view's column rings with [TrackNoticeRing].
Color? trackNoticeRing(BuildContext context, int channel) {
  final tone = context.selectNotices<NoticeTone?>(
    (state) => state.trackMessage(channel)?.notice.tone,
  );
  return tone == null ? null : NoticePalette.resolve(context, tone).line;
}

/// A dashed white ring round [channel]'s column while a message it caused
/// is up (SEG-230, `Stage notices / Passing`): 3 px, drawn over the
/// column's own edge, coming up in 160 ms and going in 120 ms.
class TrackNoticeRing extends StatelessWidget {
  /// Creates a [TrackNoticeRing] round [child].
  const new({
    required this.channel,
    required this.child,
    this.radius = 18,
    super.key,
  });

  /// The track whose message rings it.
  final int channel;

  /// The column.
  final Widget child;

  /// The ring's corner radius: the board's 18, one more than the column's
  /// 17, so the 3 px dashes sit on the column's rounded edge.
  final double radius;

  @override
  Widget build(BuildContext context) {
    final up = context.selectNotices<bool>(
      (state) => state.trackMessage(channel) != null,
    );
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              key: Key('track_notice_ring_$channel'),
              opacity: up ? 1 : 0,
              duration: up ? stageNoticeIn : stageNoticeOut,
              curve: Curves.easeOut,
              child: CustomPaint(painter: _DashedRing(radius: radius)),
            ),
          ),
        ),
      ],
    );
  }
}

/// The board's `3px dashed` edge: dashes three times the width, with gaps
/// as long, evened out round each corner-to-corner run.
class _DashedRing extends CustomPainter {
  const new({required this.radius});

  final double radius;

  static const double _width = 3;
  static const double _dash = 3 * _width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(_width / 2);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final paint = Paint()
      ..color = StagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = _width;
    for (final metric in path.computeMetrics()) {
      // A whole number of dash-and-gap pairs, so the ring closes evenly.
      final pairs = math.max(1, (metric.length / (2 * _dash)).round());
      final step = metric.length / pairs;
      for (var start = 0.0; start < metric.length - 0.5; start += step) {
        canvas.drawPath(metric.extractPath(start, start + step / 2), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRing oldDelegate) => oldDelegate.radius != radius;
}

/// What one track's meter area says (SEG-230, `Stage notices`):
///
/// - A message the track caused takes the meter's place for as long as it
///   is up: the mark, the short cause in capitals, the message and what to
///   do, centred on the column's own background (owner, SEG-230). The
///   meter keeps running behind it, hidden, and comes back as it was.
/// - Each value a brief confirmation moved on this track (an expression
///   pedal, the encoder), over the top of the meter: `LEVEL` and `74%`.
///   No card covers the stage.
///
/// Neither takes a touch, so a tap still reaches the column. While the
/// area says something more pressing ([yields]: an action queued on the
/// track) both step aside, the column only rings, and the band says them.
class TrackNotice extends StatelessWidget {
  /// Creates a [TrackNotice] for [channel] over [child].
  const new({
    required this.channel,
    required this.child,
    this.yields = false,
    super.key,
  });

  /// The track whose message this shows.
  final int channel;

  /// The area's own content.
  final Widget child;

  /// Whether the area's own content wins over the message for now.
  final bool yields;

  @override
  Widget build(BuildContext context) {
    final message = context.selectNotices<ShownNotice?>(
      (state) => state.trackMessage(channel),
    );
    // The brief confirmation on screen, when it moved this track.
    final brief = context.selectNotices<ShownNotice?>((state) {
      final shown = state.held ? null : state.message;
      final notice = shown?.notice;
      if (notice == null || !notice.brief) return null;
      final rows = notice.detailRows ?? const [];
      return rows.any((row) => row.channel == channel) ? shown : null;
    });
    final values = [
      for (final row in brief?.notice.detailRows ?? const <NoticeDetailRow>[])
        if (row.channel == channel) row,
    ];
    final shown = yields ? null : message;
    final Widget over;
    if (shown != null) {
      over = _TrackMessage(
        key: ValueKey('message_${shown.notice.id}'),
        channel: channel,
        notice: shown.notice,
      );
    } else if (!yields && values.isNotEmpty) {
      over = _TrackValues(
        key: const ValueKey('values'),
        channel: channel,
        rows: values,
      );
    } else {
      over = const SizedBox.shrink(key: ValueKey('none'));
    }
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // A message hides the meter whole from its first frame to its last, so
    // no edge of it shows round the words, even as they fade (owner change,
    // SEG-230). The meter comes back once the words have faded out.
    final covered = shown != null;
    final back = stageNoticeOut + stageNoticeIn;
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedOpacity(
          opacity: covered ? 0 : 1,
          duration: covered ? Duration.zero : back,
          curve: covered
              ? Curves.linear
              : Interval(
                  stageNoticeOut.inMicroseconds / back.inMicroseconds,
                  1,
                  curve: Curves.easeOut,
                ),
          child: child,
        ),
        IgnorePointer(
          child: AnimatedSwitcher(
            duration: stageNoticeIn,
            reverseDuration: stageNoticeOut,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeOut,
            layoutBuilder: (current, previous) =>
                Stack(fit: StackFit.expand, children: [...previous, ?current]),
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: still
                  ? child
                  : ScaleTransition(
                      scale: Tween<double>(
                        begin: 0.96,
                        end: 1,
                      ).animate(animation),
                      child: child,
                    ),
            ),
            child: over,
          ),
        ),
      ],
    );
  }
}

/// The message itself, in place of the meter, on the column's own ground.
class _TrackMessage extends StatelessWidget {
  const new({required this.channel, required this.notice, super.key});

  final int channel;
  final Notice notice;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final overline = notice.overline?.call(l10n);
    final body = notice.body?.call(l10n);
    final mark = switch (notice.tone) {
      NoticeTone.success || NoticeTone.warning => StagePalette.ink,
      NoticeTone.neutral || NoticeTone.critical => StagePalette.muted,
    };
    return Semantics(
      liveRegion: true,
      container: true,
      child: KeyedSubtree(
        key: Key('track_notice_$channel'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          // The console's columns hold the whole message at full size; a
          // smaller window (a desktop, a test) cuts it at the area's edges
          // rather than shrinking the type.
          child: LayoutBuilder(
            builder: (context, constraints) => ClipRect(
              child: OverflowBox(
                minHeight: 0,
                maxHeight: double.infinity,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 14,
                  children: [
                    // A short area (a Wave view row) keeps the words and
                    // leaves the mark out.
                    if (NoticeGlyph.shows(notice) &&
                        constraints.maxHeight >= _markRoom)
                      NoticeGlyph(notice: notice, size: 40),
                    if (overline != null)
                      AppText(
                        overline.toUpperCase(),
                        key: Key('track_notice_overline_$channel'),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: mark,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.6,
                        ),
                      ),
                    AppText(
                      notice.title(l10n),
                      key: Key('track_notice_title_$channel'),
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: StagePalette.ink,
                        fontSize: 30,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                    if (body != null)
                      AppText(
                        body,
                        key: Key('track_notice_body_$channel'),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: StagePalette.muted,
                          fontSize: 22,
                          height: 1.35,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The least height that holds the mark as well as the words.
  static const double _markRoom = 240;
}

/// A brief confirmation's values on this track, at the top of its meter:
/// what moved in small capitals and the value large, in a slot of fixed
/// width so a shorter reading does not move it (`Stage notices / Brief`).
class _TrackValues extends StatelessWidget {
  const new({required this.channel, required this.rows, super.key});

  final int channel;
  final List<NoticeDetailRow> rows;

  static const TextStyle _value = TextStyle(
    color: StagePalette.ink,
    fontSize: 56,
    fontWeight: FontWeight.w700,
    height: 1,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          key: Key('track_notice_values_$channel'),
          padding: const EdgeInsets.only(top: 22),
          child: ClipRect(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                for (final row in rows)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 2,
                    children: [
                      AppText(
                        (row.short ?? row.label)(l10n).toUpperCase(),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: StagePalette.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.6,
                        ),
                      ),
                      AppText(
                        row.value(l10n),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        style: _value,
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
