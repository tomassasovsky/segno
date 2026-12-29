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

  /// The backups copying now, by title, each with its share copied.
  final Map<String, double> _running = {};

  void _onProgress(DriveExportProgress progress) {
    if (progress.purpose != WritePurpose.backup || _notices.isClosed) return;
    if (progress.ended) {
      _running.remove(progress.title);
    } else {
      _running[progress.title] = progress.fraction;
    }
    // The band says the backup that reported last while any copies; it goes
    // when the last one ends.
    if (_running.isEmpty) {
      _notices.clear(AppNoticeId.backup);
      return;
    }
    final last = progress.ended ? _running.entries.last : null;
    final title = last?.key ?? progress.title;
    final fraction = last?.value ?? progress.fraction;
    _notices.raise(
      Notice(
        id: AppNoticeId.backup,
        icon: NoticeIcon.usb,
        title: (l10n) => l10n.backupBandTitle(title),
        // The share copied, where the board counts tracks: the copy
        // reports bytes (owner change).
        body: (l10n) => l10n.backupBandShare((fraction * 100).floor()),
        progress: fraction,
      ),
    );
  }

  /// Stops listening.
  Future<void> close() => _subscription.cancel();
}
