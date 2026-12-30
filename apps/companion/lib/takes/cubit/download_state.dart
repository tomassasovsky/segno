part of 'download_cubit.dart';

/// The takes that come to this device.
class const DownloadState({
  /// The one that comes now, or that waits to go on.
  final TakeDownload? download,

  /// The ids of the takes whose tracks come after it.
  final List<String> next = const [],

  /// The take whose tracks were all here just now.
  final String? finished,

  /// Those that could not come, by take.
  final Map<String, TakeDownload> failed = const {},
}) extends Equatable {
  /// The download of the take [takeId], or null when none runs, waits or
  /// failed.
  TakeDownload? of(String takeId) =>
      download?.takeId == takeId ? download : failed[takeId];

  /// Whether the take [takeId] comes, now or once the console lets it.
  bool isComing(String takeId) =>
      next.contains(takeId) ||
      switch (of(takeId)) {
        TakeDownload(:final halt) =>
          halt != DownloadHalt.space && halt != DownloadHalt.gone,
        null => false,
      };

  /// The download of every track of the take [takeId], or null when none runs,
  /// waits or failed.
  TakeDownload? tracksOf(String takeId) => switch (of(takeId)) {
    final download? when download.files == TakeFiles.everyTrack => download,
    _ => null,
  };

  /// Whether every track of the take [takeId] comes.
  bool areComing(String takeId) =>
      isComing(takeId) && (next.contains(takeId) || tracksOf(takeId) != null);

  @override
  List<Object?> get props => [download, next, finished, failed];
}
