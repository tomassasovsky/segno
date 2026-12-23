import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/library/cubit/library_sounds_cubit.dart';
import 'package:storage_repository/storage_repository.dart';

class _MockStorage extends Mock implements StorageRepository;

RemovableVolume _volume(int generation) => RemovableVolume(
  generation: generation,
  fingerprint: 'f$generation',
  label: 'USB',
  fsType: 'vfat',
  sizeBytes: 1 << 30,
  status: RemovableVolumeStatus.mounted,
  mountPoint: '/media/usb$generation',
);

FxUserPreset _sound(String name) => FxUserPreset(
  id: name,
  name: name,
  entries: [BuiltInEffect(type: TrackEffectType.delay)],
  isRack: false,
);

void main() {
  late StorageRepository storage;
  late StreamController<List<RemovableVolume>> volumes;
  late List<RemovableVolume> current;
  late Map<String, String> onDrive;

  setUp(() {
    storage = _MockStorage();
    volumes = StreamController<List<RemovableVolume>>.broadcast();
    current = [_volume(1)];
    onDrive = {};
    when(() => storage.volumes).thenAnswer((_) => volumes.stream);
    when(() => storage.current).thenAnswer((_) => current);
    when(
      () => storage.readDriveTexts(
        any(),
        any(),
        extension: any(named: 'extension'),
      ),
    ).thenAnswer((_) async => onDrive);
  });

  tearDown(() => volumes.close());

  test(
    'a file that is not a sound is skipped, the others still read',
    () async {
      onDrive = {
        'Warm': jsonEncode(_sound('Warm').toJson()),
        // A wrong type inside the chain: the parser casts it and throws.
        'Bad': jsonEncode({
          'id': 'b',
          'name': 'Bad',
          'isRack': false,
          'chain': '[{"type":"x"}]',
        }),
        'Broken': '{not json',
      };
      final cubit = LibrarySoundsCubit(storage: storage);
      await cubit.readDrive();
      expect(cubit.state.onDrive.map((s) => s.name), ['Warm']);
    },
  );

  test('a slow drive that is gone does not show its sounds on the next '
      'one', () async {
    final slow = Completer<Map<String, String>>();
    when(
      () =>
          storage.readDriveTexts(1, any(), extension: any(named: 'extension')),
    ).thenAnswer((_) => slow.future);
    final cubit = LibrarySoundsCubit(storage: storage);
    addTearDown(cubit.close);
    final first = cubit.readDrive();
    expect(cubit.state.drive, 1);
    current = [_volume(2)];
    await cubit.readDrive();
    slow.complete({'Warm': jsonEncode(_sound('Warm').toJson())});
    await first;
    expect(cubit.state.drive, 2);
    expect(cubit.state.onDrive, isEmpty);
  });

  test('counts the sounds the copy wrote', () async {
    Map<String, String>? written;
    when(
      () => storage.writeDriveTexts(
        any(),
        any(),
        any(),
        extension: any(named: 'extension'),
      ),
    ).thenAnswer((call) async {
      written = call.positionalArguments[2] as Map<String, String>;
    });
    final cubit = LibrarySoundsCubit(storage: storage);
    await cubit.readDrive();
    await cubit.copyToDrive([_sound('A:B'), _sound('A/B'), _sound('.Lofi')]);
    expect(written!.keys, ['A-B', 'A-B (2)', '.Lofi']);
    expect(cubit.state.copy, LibrarySoundsCopy.copied);
    expect(cubit.state.copied, 3);
  });

  test('a drive changed during a copy keeps Copy waiting, refuses a second '
      'copy, and the first copy does not report on the new drive', () async {
    final write = Completer<void>();
    when(
      () => storage.writeDriveTexts(
        any(),
        any(),
        any(),
        extension: any(named: 'extension'),
      ),
    ).thenAnswer((_) => write.future);
    final cubit = LibrarySoundsCubit(storage: storage)..watchDrives();
    final first = cubit.copyToDrive([_sound('Warm')]);
    current = [_volume(2)];
    volumes.add(current);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.drive, 2);
    expect(cubit.state.copy, LibrarySoundsCopy.copying);
    await cubit.copyToDrive([_sound('Warm')]);
    verify(
      () => storage.writeDriveTexts(
        any(),
        any(),
        any(),
        extension: any(named: 'extension'),
      ),
    ).called(1);
    write.complete();
    await first;
    expect(cubit.state.copy, LibrarySoundsCopy.idle);
    await cubit.close();
  });
}
