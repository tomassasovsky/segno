import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:backing_repository/system.dart';
import 'package:console_facts_repository/system.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/system.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/run_segno.dart';
import 'package:segno/session_directory.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/system.dart';

/// The mock flavor: a hardware-free engine that boots straight into the looper
/// with a deterministic default config, for UI work without an audio device.
///
/// The single mock engine is shared by every repository, matching the native
/// wiring in [runSegno], and the looper starts on the mock's default config.
/// Storage durability is the native client, the same one the native flavor
/// passes.
Future<void> main(List<String> args) async {
  final engine = MockAudioEngine();
  final guards = GuardRegistry();
  final decoder = MockAudioDecoder();
  final engineSnapshots = StreamController<EngineSnapshot>.broadcast(
    sync: true,
  );
  final looper = LooperRepository(
    engine: engine,
    engineSnapshots: engineSnapshots,
  );
  await runSegno(
    args,
    repository: looper,
    sessionRepository: SessionRepository(
      engine: engine,
      sessionsRoot: defaultSessionsRoot,
      guards: guards,
      syncDirectory: syncSessionDirectory,
    ),
    performanceRepository: PerformanceRepository(
      engine: engine,
      exportsRoot: defaultExportDirectory,
      guards: guards,
      reserveBytes: StorageRepository.internalReserveBytes,
      storageIo: NativeStorageIo.new,
      bootId: readKernelBootId,
    ),
    guards: guards,
    backingRepository: BackingRepository.forEngine(
      engine,
      decoder: decoder,
      store: backingStoreFor(decoder),
    ),
    instrumentRepository: InstrumentRepository(
      engine: engine,
      snapshots: engineSnapshots.stream,
    ),
    volumeSpace: engineVolumeSpace(engine),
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
