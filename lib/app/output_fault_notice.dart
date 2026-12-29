import 'dart:async';

import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/app/view/standing_notices.dart' show fxHeldList;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';

/// The warning for [outputs] that met a damaged signal (SEG-73), called what
/// the player calls them in [names], or how many there are past two, so it
/// stays on one line. The device has [channels] outputs.
///
/// It is said once a run of faults, so it is kept like detail to read in
/// full: it waits for the Power screen to go and is not lost to a newer
/// message.
Notice outputFaultNotice(
  List<int> outputs, {
  required Map<int, String> names,
  required int channels,
}) => Notice(
  id: AppNoticeId.outputFault,
  tone: NoticeTone.warning,
  detailed: true,
  title: (l10n) => outputs.length > 2
      ? l10n.outputFaultTitleMany(outputs.length)
      : l10n.outputFaultTitle(
          _called(l10n, outputs, names: names, channels: channels),
        ),
  action: NoticeAction(
    label: (l10n) => l10n.stageMenuSound,
    onPressed: () => unawaited(openSound()),
  ),
);

/// One or two [outputs] by name. Two unnamed pairs say "Outputs" once, which
/// keeps the message on one line.
String _called(
  AppLocalizations l10n,
  List<int> outputs, {
  required Map<int, String> names,
  required int channels,
}) {
  bool unnamedPair(int bus) =>
      (names[bus] ?? '').isEmpty && 2 * bus + 1 < channels;
  if (outputs case [final a, final b] when outputs.every(unnamedPair)) {
    return l10n.outputTwoPairsLabel(2 * a + 1, 2 * a + 2, 2 * b + 1, 2 * b + 2);
  }
  return fxHeldList(l10n, [
    for (final bus in outputs) l10n.outputName(names, bus, channels: channels),
  ]);
}
