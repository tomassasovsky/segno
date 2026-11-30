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
/// Where the surface can grow ([wraps]: the readout's band), a sentence too
/// long for one line is said whole instead, wrapped over as many lines as
/// it needs, so nothing a message says is lost.
class NoticeSentence extends StatelessWidget {
  /// Creates a [NoticeSentence].
  const new({
    required this.title,
    required this.titleStyle,
    this.body,
    this.bodyStyle,
    this.source,
    this.sourceStyle,
    this.bodyMinWidth,
    this.scale = 1,
    this.wraps = false,
    super.key,
  });

  /// The message.
  final String title;

  /// The message's style.
  final TextStyle titleStyle;

  /// The detail, shown when it fits.
  final String? body;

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

  /// The wrapped sentence's line height.
  static const double _wrappedLineHeight = 1.3;

  @override
  Widget build(BuildContext context) {
    final gap = context.spacing.lg * scale;
    final source = this.source;
    final body = this.body;
    return LayoutBuilder(
      builder: (context, constraints) {
        double width(String text, TextStyle? style) =>
            noticeTextWidth(context, text, style);

        final lead = source == null
            ? 0.0
            : math.min(width(source, sourceStyle), constraints.maxWidth / 3) +
                  gap;
        final bodyWidth = body == null
            ? 0.0
            : math.max(width(body, bodyStyle), bodyMinWidth ?? 0);
        final oneLine =
            lead +
                width(title, titleStyle) +
                (body == null ? 0 : gap + bodyWidth) <=
            constraints.maxWidth;
        if (wraps && !oneLine) {
          // Spaced for reading over several lines, and the gaps as spaces:
          // a wrapped paragraph has no room for a fixed gap at a line start.
          TextStyle? spaced(TextStyle? style) =>
              style?.copyWith(height: _wrappedLineHeight);
          return AppText.rich(
            TextSpan(
              children: [
                if (source != null)
                  TextSpan(text: '$source  ', style: spaced(sourceStyle)),
                TextSpan(text: title, style: spaced(titleStyle)),
                if (body != null)
                  TextSpan(text: '  $body', style: spaced(bodyStyle)),
              ],
            ),
            key: const Key('notice_sentence_wrapped'),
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
