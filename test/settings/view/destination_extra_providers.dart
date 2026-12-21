import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

/// A recorder that stays idle, for the Storage page's Save to.
class MockPerformanceRecorderCubit extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockLooper extends Mock implements LooperRepository;

/// Providers a destination's body needs beyond the ones the harness mounts
/// for every destination.
///
/// The Storage page reads a [StorageCubit], and its Save to the
/// [RecordingDestinationCubit] and the recorder: here over a build with no
/// USB, and Internal unmeasured, so the page draws the breakdown's figures
/// rather than this machine's disk. One list, so every test that opens
/// Storage gets it.
List<BlocProvider<StateStreamableSource<Object?>>> extraProviders() {
  final storage = StorageRepository(
    guards: GuardRegistry(),
    client: const UnsupportedUsbStorageClient(),
    exportsRoot: () async => '/segno-destination-harness/exports',
    volumeSpace: (_) => null,
    storageIo: const NativeStorageIo(),
  );
  final looper = _MockLooper();
  when(() => looper.state)
      .thenReturn(const LooperState(status: EngineStatus(sampleRate: 48000)));
  final recorder = MockPerformanceRecorderCubit();
  whenListen(
    recorder,
    const Stream<PerformanceRecorderState>.empty(),
    initialState: const PerformanceRecorderIdle(),
  );
  return [
    BlocProvider<StorageCubit>(
      create: (_) => StorageCubit(repository: storage, sampleRate: () => 48000),
    ),
    BlocProvider<RecordingDestinationCubit>(
      create: (_) =>
          RecordingDestinationCubit(repository: storage, looper: looper),
    ),
    BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
  ];
}
