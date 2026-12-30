import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/update/usb/cubit/free_drives_cubit.dart';
import 'package:storage_repository/storage_repository.dart';

class _MockStorage extends Mock implements StorageRepository;

RemovableVolume _volume(int generation) => RemovableVolume(
  generation: generation,
  fingerprint: 'fp',
  label: 'SEGNO USB',
  fsType: 'vfat',
  sizeBytes: 1 << 30,
  status: RemovableVolumeStatus.mounted,
  mountPoint: '/media/$generation',
);

void main() {
  test('names the drives that are plugged in and that nothing uses '
      '(SEG-187)', () async {
    final storage = _MockStorage();
    when(() => storage.current).thenReturn([_volume(1), _volume(3)]);
    final guards = GuardRegistry()
      ..enter(
        GuardKind.capture,
        const GuardScope.internal(),
        purpose: 'recording',
      );
    final backup = guards.enter(
      GuardKind.transfer,
      const GuardScope.removable(3),
      purpose: 'backup',
    );
    final cubit = FreeDrivesCubit(
      storage: storage,
      guards: guards,
      interval: const Duration(milliseconds: 1),
    );
    addTearDown(cubit.close);
    expect(cubit.state, {1});

    var next = cubit.stream.first;
    backup.release();
    expect(await next, {1, 3});

    // Pulled out and plugged in again: another generation.
    next = cubit.stream.first;
    when(() => storage.current).thenReturn([_volume(1), _volume(4)]);
    expect(await next, {1, 4});
  });
}
