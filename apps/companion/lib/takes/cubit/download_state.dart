part of 'download_cubit.dart';

/// The take that comes to this device, if one does.
class const DownloadState({final TakeDownload? download}) extends Equatable {
  /// The download of the take [takeId], or null when none runs or waits.
  TakeDownload? of(String takeId) =>
      download?.takeId == takeId ? download : null;

  /// Whether the take [takeId] comes, now or once the console lets it.
  bool isComing(String takeId) => switch (of(takeId)) {
    TakeDownload(:final halt) =>
      halt != DownloadHalt.space && halt != DownloadHalt.gone,
    null => false,
  };

  @override
  List<Object?> get props => [download];
}
