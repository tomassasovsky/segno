import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:intl/intl.dart';
import 'package:takes_repository/takes_repository.dart';

/// A place in a take, such as `2:10`, or `1:02:10` in a long one.
String timeText(Duration time) {
  String two(int number) => '$number'.padLeft(2, '0');
  final minutes = time.inMinutes % 60;
  final seconds = two(time.inSeconds % 60);
  return time.inHours > 0
      ? '${time.inHours}:${two(minutes)}:$seconds'
      : '$minutes:$seconds';
}

/// How long a take is, as people say it.
String lengthText(AppLocalizations l10n, Duration length) {
  if (length.inMinutes == 0) return l10n.takesSeconds(length.inSeconds);
  final minutes = (length.inSeconds / 60).round();
  return minutes < 60
      ? l10n.takesMinutes(minutes)
      : l10n.takesHours(minutes ~/ 60, minutes % 60);
}

/// The day of [at] as it is said at the time [now].
String dayText(AppLocalizations l10n, DateTime at, {required DateTime now}) {
  final day = at.toLocal();
  final today = now.toLocal();
  // Days of a summer time do not all have 24 hours.
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
  final locale = l10n.localeName;
  return switch (days) {
    0 => l10n.takesToday,
    1 => l10n.takesYesterday,
    > 1 && < 7 => toBeginningOfSentenceCase(
      DateFormat.EEEE(locale).format(day),
      locale,
    ),
    _ when day.year == today.year => DateFormat.MMMMd(locale).format(day),
    _ => DateFormat.yMMMMd(locale).format(day),
  };
}

/// The size of files, such as `92 MB`.
String sizeText(AppLocalizations l10n, int bytes) {
  final megabytes = bytes / 1000000;
  if (megabytes < 999.5) {
    return '${megabytes.ceil()} MB';
  }
  final gigabytes = NumberFormat('0.0', l10n.localeName);
  return '${gigabytes.format(megabytes / 1000)} GB';
}

/// When [take] was recorded and how long it is.
String takeFacts(AppLocalizations l10n, Take take, {required DateTime now}) => [
  if (take.at case final at?) dayText(l10n, at, now: now),
  lengthText(l10n, take.heardLength),
].join(', ');

/// What is in the song when [take] is sent.
String songText(AppLocalizations l10n, Take take) {
  final length = timeText(take.heardLength);
  return switch ((take.isTrimmed, take.isBalanced)) {
    (true, true) => l10n.takesSendTrimmed(length),
    (true, false) => l10n.takesSendOnlyTrimmed(length),
    (false, true) => l10n.takesSendOnlyBalanced(length),
    (false, false) => length,
  };
}

/// The one thing to know of [take] in the list, or null when it is just there.
String? takeStatus(
  AppLocalizations l10n,
  Take take, {
  required bool isComing,
}) => switch (take) {
  _ when isComing => l10n.takesDownloading,
  Take(isEdited: true) => l10n.takesEdited,
  Take(here: _?) => l10n.takesDownloaded,
  Take(isBalanced: true) => l10n.takesBalanced,
  _ => null,
};

/// Why [download] does not go on, or how far it is.
String downloadText(AppLocalizations l10n, TakeDownload download) =>
    switch (download.halt) {
      DownloadHalt.console => l10n.takesDownloadWaits,
      DownloadHalt.recording => l10n.takesWaitsRecording,
      DownloadHalt.space when download.total == 0 => l10n.takesNoRoomUnknown,
      DownloadHalt.space => l10n.takesNoRoom(sizeText(l10n, download.total)),
      DownloadHalt.gone => l10n.takesGone,
      // The console is still asked how much it is.
      null when download.total == 0 => l10n.takesDownloading,
      null => l10n.takesDownloadProgress(
        sizeText(l10n, download.bytes),
        sizeText(l10n, download.total),
      ),
    };

extension PictureWaitText on PictureWait {
  String text(AppLocalizations l10n) => switch (this) {
    PictureWait.console => l10n.takesPictureOff,
    PictureWait.recording => l10n.takesPictureRecording,
    PictureWait.playing => l10n.takesPicturePlaying,
  };
}
