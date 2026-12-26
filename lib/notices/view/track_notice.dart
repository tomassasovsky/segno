import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/model/notice.dart';
import 'package:segno/notices/notice_types.dart';
import 'package:segno/notices/view/notice_glyph.dart';
import 'package:segno/notices/view/select_notices.dart';
import 'package:segno/notices/view/stage_band_notice.dart';
import 'package:segno/theme/theme.dart';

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
              child: CustomPaint(
                painter: _DashedRing(
                  radius: radius,
                  stagePalette: context.stagePalette,
                ),
              ),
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
  const new({required this.radius, required this.stagePalette});

  final StagePalette stagePalette;

  final double radius;

  static const double _width = 3;
  static const double _dash = 3 * _width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(_width / 2);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final paint = Paint()
      ..color = stagePalette.ink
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
  bool shouldRepaint(_DashedRing oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.stagePalette != stagePalette;
}

/// What one track's meter area says (SEG-230, `Stage notices`):
///
/// - A message the track caused takes the meter's place for as long as it
///   is up: the mark, the short cause in capitals, the message and what to
///   do, centred. The meter keeps running behind it, hidden, and comes back
///   as it was. The bars and layers line above the meter stays up, and a
///   ring stays whole with the message [under] it (owner, SEG-226).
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
    this.under,
    super.key,
  });

  /// The track whose message this shows.
  final int channel;

  /// The area's own content.
  final Widget child;

  /// Whether the area's own content wins over the message for now.
  final bool yields;

  /// The side of the square [child] draws at its centre (the Rings view's
  /// ring), which stays in view with the message in the room under it. Null
  /// when the message takes the whole area. An area with too little room
  /// under the square (a small window) gives the message all of it too.
  final double? under;

  /// The least room for a message under the square: the boards leave 220.
  static const double _underRoom = 200;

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
    return LayoutBuilder(
      builder: (context, constraints) {
        final area = constraints.biggest;
        final square = math.min(under ?? 0, area.shortestSide);
        final room = (area.height - square) / 2;
        final keeps = under != null && room >= _underRoom;
        final covered = shown != null && !keeps;
        return Stack(
          fit: StackFit.expand,
          children: [
            _Covered(covered: covered, child: child),
            IgnorePointer(
              child: AnimatedSwitcher(
                duration: stageNoticeIn,
                reverseDuration: stageNoticeOut,
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeOut,
                layoutBuilder: (current, previous) => Stack(
                  fit: StackFit.expand,
                  children: [...previous, ?current],
                ),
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
                child: shown != null && keeps
                    ? Padding(
                        key: over.key,
                        padding: EdgeInsets.only(top: area.height - room),
                        child: over,
                      )
                    : over,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A mark over the loop (the Transpose chip) that steps aside while [channel]'s
/// message is up, in every view: with a ring the message sits where it does.
class TrackNoticeYield extends StatelessWidget {
  /// Creates a [TrackNoticeYield] for [channel] over [child].
  const new({
    required this.channel,
    required this.yields,
    required this.child,
    super.key,
  });

  /// The track whose message hides [child].
  final int channel;

  /// As [TrackNotice.yields]: no message shows for now.
  final bool yields;

  /// The mark.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final message = context.selectNotices<bool>(
      (state) => state.trackMessage(channel) != null,
    );
    return _Covered(covered: message && !yields, child: child);
  }
}

/// Hides [child] while a message covers it.
///
/// It hides whole from the message's first frame to its last, so no edge of it
/// shows round the words, even as they fade (owner change, SEG-230), and comes
/// back once the words have faded out.
class _Covered extends StatelessWidget {
  const new({required this.covered, required this.child});

  final bool covered;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final back = stageNoticeOut + stageNoticeIn;
    return AnimatedOpacity(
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
    );
  }
}

/// The message itself, in place of the meter.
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
      NoticeTone.success || NoticeTone.warning => context.stagePalette.ink,
      NoticeTone.neutral || NoticeTone.critical => context.stagePalette.muted,
    };
    return Semantics(
      liveRegion: true,
      container: true,
      child: KeyedSubtree(
        key: Key('track_notice_$channel'),
        child: Padding(
          // 20, not the boards' 28: the app's letters run a little wider than
          // the boards', and the words break where the boards break them.
          padding: const EdgeInsets.symmetric(horizontal: 20),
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
                  spacing: _gap,
                  children: [
                    // Words that fill the area leave the mark out.
                    if (NoticeGlyph.shows(notice) &&
                        _markSize + _gap + _wordsHeight(context, constraints) <=
                            constraints.maxHeight)
                      NoticeGlyph(notice: notice, size: _markSize),
                    if (overline != null)
                      AppText(
                        overline.toUpperCase(),
                        key: Key('track_notice_overline_$channel'),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _overline.copyWith(color: mark),
                      ),
                    AppText(
                      notice.title(l10n),
                      key: Key('track_notice_title_$channel'),
                      textAlign: TextAlign.center,
                      maxLines: _titleLines,
                      overflow: TextOverflow.ellipsis,
                      style: _title(context),
                    ),
                    if (body != null)
                      AppText(
                        body,
                        key: Key('track_notice_body_$channel'),
                        textAlign: TextAlign.center,
                        maxLines: _bodyLines,
                        overflow: TextOverflow.ellipsis,
                        style: _body(context),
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

  static const double _markSize = 40;
  static const double _gap = 14;
  static const int _titleLines = 3;
  static const int _bodyLines = 2;

  static const TextStyle _overline = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w700,
    letterSpacing: 1.6,
  );
  static TextStyle _title(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 30,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );
  static TextStyle _body(BuildContext context) =>
      TextStyle(color: context.stagePalette.muted, fontSize: 22, height: 1.35);

  /// How tall the words lay out at [constraints]' width.
  double _wordsHeight(BuildContext context, BoxConstraints constraints) {
    final l10n = context.l10n;
    final ambient = DefaultTextStyle.of(context).style;
    double heightOf(String text, TextStyle style, int lines) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: ambient.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        textHeightBehavior: kAppTextHeightBehavior,
        maxLines: lines,
        ellipsis: '…',
      )..layout(maxWidth: constraints.maxWidth);
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final overline = notice.overline?.call(l10n);
    final body = notice.body?.call(l10n);
    return [
      if (overline != null)
        heightOf(overline.toUpperCase(), _overline, 1) + _gap,
      heightOf(notice.title(l10n), _title(context), _titleLines),
      if (body != null) heightOf(body, _body(context), _bodyLines) + _gap,
    ].fold(0, (sum, height) => sum + height);
  }
}

/// A brief confirmation's values on this track, at the top of its meter:
/// what moved in small capitals and the value large, in a slot of fixed
/// width so a shorter reading does not move it (`Stage notices / Brief`).
class _TrackValues extends StatelessWidget {
  const new({required this.channel, required this.rows, super.key});

  final int channel;
  final List<NoticeDetailRow> rows;

  static TextStyle _value(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 56,
    fontWeight: FontWeight.w700,
    height: 1,
    fontFeatures: const [FontFeature.tabularFigures()],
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
                        style: TextStyle(
                          color: context.stagePalette.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.6,
                        ),
                      ),
                      AppText(
                        row.value(l10n),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        style: _value(context),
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
