import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';

void main() {
  const pad = AbletonSound(
    device: 'Drift',
    presetName: 'Warm pad',
    values: {'Filter_Frequency': 0.4},
  );
  const saved = SavedSound(id: 'a', name: 'Warm pad', sound: pad);

  test('saved sounds survive their stored form', () {
    expect(decodeSavedSounds(encodeSavedSounds(const [saved])), [saved]);
    expect(decodeSavedSounds(null), isEmpty);
    expect(() => decodeSavedSounds('{}'), throwsFormatException);
    expect(() => decodeSavedSounds('[1]'), throwsFormatException);
  });

  test('the saved place is one place', () {
    expect(const SavedPresets().props, isEmpty);
  });

  group('AbletonLibrary.withSaved', () {
    const found = AbletonLibrary(
      devices: [
        AbletonDeviceGroup(
          device: 'Drift',
          playable: true,
          folders: [AbletonFolder(name: 'Pads', presets: [])],
        ),
      ],
    );

    test('puts a Saved folder first in the sound device', () {
      final drift = found.withSaved(const [saved]).byDevice('Drift')!;
      expect(drift.folders.first.saved, isTrue);
      expect(drift.folders.first.presets.single.path, 'saved:a');
      expect(drift.folders.first.presets.single.sound, pad);
      expect(drift.folders.last.name, 'Pads');
    });

    test('lists a device that only has saved sounds', () {
      final library = const AbletonLibrary().withSaved(const [saved]);
      expect(library.devices.single.device, 'Drift');
      expect(library.devices.single.playable, isTrue);
    });

    test('leaves a device with nothing saved as it was', () {
      const other = AbletonLibrary(
        devices: [
          AbletonDeviceGroup(device: 'Operator', playable: true, folders: []),
        ],
      );
      final operator = other.withSaved(const [saved]).byDevice('Operator');
      expect(operator, same(other.devices.single));
    });

    test('is the library itself with nothing saved', () {
      expect(found.withSaved(const []), same(found));
    });
  });
}
