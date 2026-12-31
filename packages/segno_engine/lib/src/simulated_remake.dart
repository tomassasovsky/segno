import 'package:segno_engine/src/audio_engine.dart';

/// The remake of a take's track without an engine that renders one, shared by
/// `MockAudioEngine` and the test fakes: it keeps what was asked for and
/// answers [remakeEnd]. It writes no files.
mixin SimulatedRemake implements EnginePerformanceCapture {
  /// What was asked for, in order.
  final List<({String captureDir, String spec, String out})> remakes = [];

  /// What [remakeResult] answers; null while the work runs.
  EngineResult? remakeEnd = EngineResult.ok;

  /// What [remakeFrames] answers.
  int remakeReady = 0;

  @override
  EngineResult remakeBegin(
    String captureDir, {
    required String spec,
    required String out,
  }) {
    if (captureDir.isEmpty || out.isEmpty) return EngineResult.invalid;
    if (remakeEnd == null) return EngineResult.alreadyRunning;
    remakes.add((captureDir: captureDir, spec: spec, out: out));
    return EngineResult.ok;
  }

  @override
  int remakeFrames() => remakeReady;

  @override
  EngineResult? remakeResult() => remakeEnd;

  @override
  void remakeCancel() => remakeEnd ??= EngineResult.notReady;
}
