import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notice_types.dart';

/// What a bar says after a message's title (SEG-230): its body, except that
/// a confirmation with values per target says the values no track column on
/// screen shows. [onCard] says which tracks' columns are on screen; null
/// on a screen with none, where every value is said.
String? noticeBodyText(
  Notice notice,
  AppLocalizations l10n, {
  bool Function(int channel)? onCard,
}) {
  final rows = notice.detailRows;
  if (rows == null) return notice.body?.call(l10n);
  final elsewhere = [
    for (final row in rows)
      if (row.channel == null || onCard == null || !onCard(row.channel!)) row,
  ];
  if (elsewhere.isEmpty) return null;
  if (rows.length == 1) return notice.body?.call(l10n);
  return elsewhere
      .map((row) => '${row.label(l10n)} ${row.value(l10n)}')
      .join(' · ');
}
