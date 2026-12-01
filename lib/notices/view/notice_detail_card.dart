import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/cubit/notices_cubit.dart';
import 'package:segno/notices/model/notice.dart';
import 'package:segno/notices/view/notice_countdown.dart';
import 'package:segno/notices/view/notice_palette.dart';
import 'package:segno/notices/view/select_notices.dart';
import 'package:segno/theme/theme.dart';

/// A brief bottom card for notices that name several changed targets.
class NoticeDetailCard extends StatelessWidget {
  /// Creates a [NoticeDetailCard].
  const new({super.key});

  /// How far the card sits above the bottom of the stage. The footer occupies
  /// the bottom 66 pixels (22 under the strip and 44 of strip), so this leaves
  /// the transport clear and holds the card in the lower part of the tracks.
  static const double bottomInset = 184;

  @override
  Widget build(BuildContext context) {
    final shown = context.selectNotices<ShownNotice?>((state) {
      final notice = state.message;
      return notice?.notice.detailRows == null ? null : notice;
    });
    if (shown == null) return const SizedBox.shrink();

    final notice = shown.notice;
    final rows = notice.detailRows!;
    final l10n = context.l10n;
    final surface = context.surface;
    final spacing = context.spacing;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, bottomInset),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: IgnorePointer(
            child: Semantics(
              container: true,
              liveRegion: true,
              child: DecoratedBox(
                key: const Key('notice_detail_card'),
                decoration: BoxDecoration(
                  color: surface.cardHigh,
                  border: Border.all(color: surface.borderSubtle),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.all(spacing.lg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  noticeIconData(
                                    notice.icon ?? NoticeIcon.layers,
                                  ),
                                  color: surface.textSecondary,
                                  size: 32,
                                ),
                                SizedBox(width: spacing.md),
                                Expanded(
                                  child: Text(
                                    notice.title(l10n),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: surface.textPrimary,
                                      fontFamily: SurfaceTheme.displayFont,
                                      fontSize: 28,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(height: spacing.lg),
                            for (final (index, row)
                                in rows.take(3).indexed) ...[
                              if (index > 0) SizedBox(height: spacing.md),
                              _NoticeDetailRow(row: row),
                            ],
                            if (rows.length > 3) ...[
                              SizedBox(height: spacing.md),
                              Text(
                                l10n.externalFeedbackMoreTargets(
                                  rows.length - 3,
                                ),
                                style: TextStyle(
                                  color: surface.textSecondary,
                                  fontFamily: SurfaceTheme.displayFont,
                                  fontSize: 20,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      NoticeCountdown(
                        key: ValueKey(shown.serial),
                        shown: shown,
                        builder: (context, value) => LinearProgressIndicator(
                          value: value,
                          minHeight: 4,
                          backgroundColor: surface.line,
                          valueColor: AlwaysStoppedAnimation(surface.success),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoticeDetailRow extends StatelessWidget {
  const new({required this.row});

  final NoticeDetailRow row;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final value = row.value(l10n);
    final isOn = value.toUpperCase() == l10n.externalConditionOn.toUpperCase();
    final isOff =
        value.toUpperCase() == l10n.externalConditionOff.toUpperCase();
    return Row(
      children: [
        Expanded(
          child: Text(
            row.label(l10n),
            style: TextStyle(
              color: surface.textPrimary,
              fontFamily: SurfaceTheme.displayFont,
              fontSize: 26,
            ),
          ),
        ),
        SizedBox(width: context.spacing.md),
        Text(
          isOn || isOff ? value.toUpperCase() : value,
          style: TextStyle(
            color: isOn ? surface.success : surface.textSecondary,
            fontFamily: SurfaceTheme.displayFont,
            fontSize: 22,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
