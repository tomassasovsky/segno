import 'dart:async';

import 'package:segno/app/app_notices.dart';
import 'package:segno/notices/notices.dart';
import 'package:storage_repository/storage_repository.dart';

/// Says in the stage's band that a session is being backed up to USB
/// (SEG-230, `System / Backing up`): the drive's mark, `Backing up Evening
/// loop`, the share copied ("62%"), and a line that fills as the copy
/// goes.
///
/// A backup keeps copying after the Library that started it closes, so the
/// message stands for as long as the copy runs, whoever is on screen, and
/// goes when it ends. How it ended is the Library's to say.
class BackupNotices {
  /// Starts saying the backups [exports] reports, in the notice centre.
  new({required Stream<DriveExportProgress> exports, required this._notices}) {
    _subscription = exports.listen(_onProgress);
  }

  final NoticesCubit _notices;
  late final StreamSubscription<DriveExportProgress> _subscription;

  void _onProgress(DriveExportProgress progress) {
    if (progress.purpose != WritePurpose.backup || _notices.isClosed) return;
    if (progress.ended) {
      _notices.clear(AppNoticeId.backup);
      return;
    }
    final title = progress.title;
    _notices.raise(
      Notice(
        id: AppNoticeId.backup,
        icon: NoticeIcon.usb,
        title: (l10n) => l10n.backupBandTitle(title),
        // The share copied, where the board counts tracks: the copy
        // reports bytes (owner change).
        body: (l10n) => l10n.backupBandShare((progress.fraction * 100).floor()),
        progress: progress.fraction,
      ),
    );
  }

  /// Stops listening.
  Future<void> close() => _subscription.cancel();
}
