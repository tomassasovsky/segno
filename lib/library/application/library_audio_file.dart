import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:session_repository/session_repository.dart';

/// Where [item]'s one audio file is, and what has to be held so that it stays
/// there: the take, the session or the file itself. A take is heard through
/// its listening copy. One in parts has no one file: ask
/// [CaptureSummary.masterParts] first.
Future<({String held, String path})> libraryAudioFile(
  LibraryAudioItem item, {
  required PerformanceRepository performance,
  required SessionRepository sessions,
}) async {
  switch (item) {
    case LibraryRecording(:final capture):
      final file = performance.listeningParts(capture).single.file;
      return (held: capture.path, path: '${capture.path}/$file');
    case LibraryMixdown(:final session):
      final bundle = await sessions.bundlePathOf(session.id);
      return (held: bundle, path: '$bundle/${SessionRepository.mixdownName}');
    case LibrarySavedAudio(:final file):
      return (held: file.path, path: file.path);
    case LibraryImported(:final asset):
      return (held: asset.path, path: asset.path);
    // Where it is now: it is copied into the console before it is used.
    case LibraryDriveAudio(:final path):
      return (held: path, path: path);
  }
}
