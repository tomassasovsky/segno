import 'package:mocktail/mocktail.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:storage_repository/storage_repository.dart';

class _MockStorageRepository extends Mock implements StorageRepository;

/// A [StorageCubit] that has read nothing yet, over an Internal that is
/// nearly full when [low]. Its state says so only once something asks it to
/// read ([StorageCubit.refresh]).
StorageCubit testStorageCubit({bool low = false}) {
  const internal = StorageDestination.internal();
  final repository = _MockStorageRepository();
  when(() => repository.isRemovableSupported).thenReturn(false);
  when(() => repository.volumes).thenAnswer((_) => const Stream.empty());
  when(() => repository.readers).thenAnswer((_) => const Stream.empty());
  when(() => repository.space(internal)).thenAnswer(
    (_) async =>
        (totalBytes: 128000000000, freeBytes: low ? 200000000 : 64000000000),
  );
  when(() => repository.recordingTimeRemaining(internal, any()))
      .thenAnswer((_) async => null);
  return StorageCubit(repository: repository, sampleRate: () => 48000);
}
