import 'package:segno_engine/src/audio_engine.dart';

/// The listening copy of a recording without an engine that writes one, shared
/// by `MockAudioEngine` and the test fakes: it keeps what was asked for and
/// answers [listeningCopyEnd]. It writes no files.
mixin SimulatedListeningCopy implements EnginePerformanceCapture {
  /// The takes a listening copy was begun for, in order.
  final List<String> listeningCopies = [];

  /// What [listeningCopyResult] answers; null while the work runs.
  EngineResult? listeningCopyEnd = EngineResult.ok;

  @override
  EngineResult listeningCopyBegin(String captureDir, List<String> files) {
    if (captureDir.isEmpty || files.isEmpty) return EngineResult.invalid;
    if (listeningCopyEnd == null) return EngineResult.alreadyRunning;
    listeningCopies.add(captureDir);
    return EngineResult.ok;
  }

  @override
  EngineResult? listeningCopyResult() => listeningCopyEnd;

  @override
  void listeningCopyCancel() => listeningCopyEnd ??= EngineResult.notReady;
}
