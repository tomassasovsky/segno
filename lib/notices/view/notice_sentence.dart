import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// A notice's words on one line (#1562): the track's name when a track
/// caused it, the title, and the body, all on the title's baseline.
///
/// The body is the detail and is shown whole or not at all: when the line
/// has no room for it, it is left out rather than cut, and only a title too
/// long for the room is cut short. So a message never ends in a cut-off
/// second part, in a wide bar or a narrow one.
///
/// Where the surface can grow ([wraps]), a sentence too long for one line
/// is said whole instead: the body on its own line under the title, both
/// centred, where each fits a line, and otherwise wrapped over as many lines
/// as it needs, or over [maxLines] at most, so nothing a message says is lost.
class NoticeSentence extends StatelessWidget {
  /// Creates a [NoticeSentence].
  const new({
    required this.title,
    required this.titleStyle,
    this.body,
    this.shortBody,
    this.bodyStyle,
    this.source,
    this.sourceStyle,
    this.bodyMinWidth,
    this.scale = 1,
    this.wraps = false,
    this.maxLines,
    this.wrappedFontSize,
    super.key,
  });

  /// The message.
  final String title;

  /// The message's style.
  final TextStyle titleStyle;

  /// The detail, shown when it fits.
  final String? body;

  /// The detail said instead where [body] does not fit on one line.
  final String? shortBody;

  /// The detail's style.
  final TextStyle? bodyStyle;

  /// The name of the track that caused it, before the title.
  final String? source;

  /// The track name's style.
  final TextStyle? sourceStyle;

  /// The least width the body keeps. A confirmation's value uses it so a
  /// shorter reading does not move the title.
  final double? bodyMinWidth;

  /// The factor a proportional surface (the readout) draws at: the gaps
  /// follow its type.
  final double scale;

  /// Whether a sentence too long for one line wraps whole rather than
  /// leaving its body out.
  final bool wraps;

  /// The most lines a wrapped sentence takes; past them it ends in an
  /// ellipsis. Null: as many as it needs.
  final int? maxLines;

  /// The type size of a wrapped sentence, where it differs from one line's:
  /// the band's two lines are smaller so they hold more words.
  final double? wrappedFontSize;

  /// The wrapped sentence's line height.
  static const double _wrappedLineHeight = 1.3;

  @override
  Widget build(BuildContext context) {
    final gap = context.spacing.lg * scale;
    final source = this.source;
    return LayoutBuilder(
      builder: (context, constraints) {
        double width(String text, TextStyle? style) =>
            noticeTextWidth(context, text, style);

        final lead = source == null
            ? 0.0
            : math.min(width(source, sourceStyle), constraints.maxWidth / 3) +
                  gap;
        bool fitsOneLine(String? body) =>
            lead +
                width(title, titleStyle) +
                (body == null
                    ? 0
                    : gap +
                          math.max(
                            width(body, bodyStyle),
                            bodyMinWidth ?? 0,
                          )) <=
            constraints.maxWidth;
        // Spaced for reading over several lines, and the gaps as spaces:
        // a wrapped paragraph has no room for a fixed gap at a line start.
        TextStyle? spaced(TextStyle? style) => style?.copyWith(
          height: _wrappedLineHeight,
          fontSize: wrappedFontSize,
        );
        TextSpan sentence(String? body, {bool stacked = false}) => TextSpan(
          children: [
            if (source != null)
              TextSpan(text: '$source  ', style: spaced(sourceStyle)),
            TextSpan(text: title, style: spaced(titleStyle)),
            if (body != null)
              TextSpan(
                text: '${stacked ? '\n' : '  '}$body',
                style: spaced(bodyStyle),
              ),
          ],
        );
        // Whether the sentence with [body] holds in [lines]. With no cap every
        // sentence does.
        bool holds(String? body, {int? lines, bool stacked = false}) {
          if (lines == null) return true;
          final painter = TextPainter(
            text: TextSpan(
              style: DefaultTextStyle.of(context).style,
              children: [sentence(body, stacked: stacked)],
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: lines,
          )..layout(maxWidth: constraints.maxWidth);
          final exceeds = painter.didExceedMaxLines;
          painter.dispose();
          return !exceeds;
        }

        final full = this.body;
        final body = shortBody == null || fitsOneLine(full) ? full : shortBody;
        final oneLine = fitsOneLine(body);
        // Past the line cap the body gives way first, whole, as it does on
        // one line; only a title longer than the cap is cut.
        final wrapsWithBody = wraps && !oneLine && holds(body, lines: maxLines);
        final stacked =
            wrapsWithBody &&
            body != null &&
            holds(body, lines: 2, stacked: true);
        final titleOneLine =
            lead + width(title, titleStyle) <= constraints.maxWidth;
        if (wrapsWithBody || (wraps && !oneLine && !titleOneLine)) {
          return AppText.rich(
            sentence(wrapsWithBody ? body : null, stacked: stacked),
            key: const Key('notice_sentence_wrapped'),
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            // As wide as its longest line, so a message centred on its
            // surface stays centred when it wraps.
            textWidthBasis: TextWidthBasis.longestLine,
          );
        }
        final showsBody = body != null && oneLine;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            // A long track name is cut short at a third of the line, so
            // the message itself keeps the room.
            if (source != null) ...[
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth / 3),
                child: AppText(
                  source,
                  key: const Key('notice_sentence_source'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: sourceStyle,
                ),
              ),
              SizedBox(width: gap),
            ],
            Flexible(
              child: AppText(
                title,
                key: const Key('notice_sentence_title'),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: titleStyle,
              ),
            ),
            if (showsBody) ...[
              SizedBox(width: gap),
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: bodyMinWidth ?? 0),
                child: AppText(
                  body,
                  key: const Key('notice_sentence_body'),
                  maxLines: 1,
                  softWrap: false,
                  style: bodyStyle,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// How wide [text] is drawn on one line in [style] under [context]'s ambient
/// style, direction and text scale: what the notice surfaces measure to
/// decide what fits.
double noticeTextWidth(BuildContext context, String text, TextStyle? style) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: DefaultTextStyle.of(context).style.merge(style),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// How wide a confirmation's value keeps, in [style]: the widest reading an
/// expression pedal shows, so the title beside it does not move.
double noticeValueSlotWidth(BuildContext context, TextStyle? style) {
  final l10n = context.l10n;
  var width = 0.0;
  for (final sample in [
    '−00.0 dB',
    '100%',
    l10n.routingPanLeftAmount(100),
    l10n.routingPanRightAmount(100),
  ]) {
    width = math.max(width, noticeTextWidth(context, sample, style));
  }
  return width;
}
