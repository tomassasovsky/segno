import 'package:segno/app/app_notices.dart';
import 'package:segno/app/view/standing_notices.dart' show fxHeldList;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';

/// The warning for [outputs] that met a damaged signal (SEG-73), called what
/// the player calls them in [names]. The device has [channels] outputs.
///
/// It is said once a run of faults, so it is detail to read in full: it waits
/// for the Power screen to go and is not lost to a newer message.
Notice outputFaultNotice(
  List<int> outputs, {
  required Map<int, String> names,
  required int channels,
}) => Notice(
  id: AppNoticeId.outputFault,
  tone: NoticeTone.warning,
  detailed: true,
  title: (l10n) => l10n.outputFaultTitle(
    fxHeldList(l10n, [
      for (final bus in outputs)
        l10n.outputName(names, bus, channels: channels),
    ]),
  ),
  body: (l10n) => l10n.outputFaultBody,
);
