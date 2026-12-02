import 'package:backing_repository/system.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/system.dart';
import 'package:segno/app/run_segno.dart';

/// The mock flavor: a hardware-free engine that boots straight into the looper
/// with a deterministic default config, for UI work without an audio device.
///
/// [runSegno] wires every audio repository over the one mock engine, as it
/// wires them over the native engine, and the looper starts on the mock's
/// default config.
Future<void> main(List<String> args) {
  final engine = MockAudioEngine();
  return runSegno(
    args,
    engine: engine,
    decoder: MockAudioDecoder(),
    startConfig: mockStartConfig(engine),
  );
}

/// The config the mock flavor opens [engine] on: the mock's own defaults,
/// one interface for playback and capture.
EngineConfig mockStartConfig(MockAudioEngine engine) {
  final defaults = engine.defaultConfig;
  return EngineConfig(
    sampleRate: defaults.sampleRate,
    bufferFrames: defaults.bufferFrames,
    inputChannels: defaults.inputChannels,
    outputChannels: defaults.outputChannels,
    playbackDeviceId: defaults.playbackDeviceId,
    captureDeviceId: defaults.captureDeviceId,
  );
}
