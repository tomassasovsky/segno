import 'package:backing_repository/backing_repository.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/directory_sync.dart';
import 'package:segno/app/run_segno.dart';
import 'package:segno/session_directory.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// The mock flavor: a hardware-free engine that boots straight into the looper
/// with a deterministic default config, for UI work without an audio device.
///
/// The mock engine and its start config come from [createMockEngine]. The
/// single mock engine is shared by all four repositories, matching the native
/// wiring in [runSegno]. Storage durability is the native client, the same
/// one the native flavor passes.
Future<void> main(List<String> args) async {
  final mock = createMockEngine();
  final guards = GuardRegistry();
  final decoder = createMockAudioDecoder();
  final looper = LooperRepository(engine: mock.engine);
  await runSegno(
    args,
    repository: looper,
    sessionRepository: SessionRepository(
      engine: mock.engine,
      sessionsRoot: defaultSessionsRoot,
      guards: guards,
      syncDirectory: syncSessionDirectory,
    ),
    performanceRepository: PerformanceRepository(
      engine: mock.engine,
      exportsRoot: defaultExportDirectory,
      guards: guards,
      reserveBytes: StorageRepository.internalReserveBytes,
      storageIo: NativeStorageIo.new,
    ),
    guards: guards,
    backingRepository: BackingRepository.forEngine(
      mock.engine,
      decoder: decoder,
      store: backingStoreFor(decoder),
    ),
    instrumentRepository: InstrumentRepository(
      engine: mock.engine,
      snapshots: looper.engineSnapshots,
    ),
    startConfig: mock.startConfig,
  );
}
