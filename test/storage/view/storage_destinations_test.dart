import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/storage/view/storage_destinations.dart';
import 'package:storage_repository/storage_repository.dart';

RemovableVolume _volume({
  int generation = 1,
  String label = 'SEGNO USB',
  RemovableVolumeStatus status = RemovableVolumeStatus.mounted,
  int? writeBytesPerSecond = 16777216,
}) => RemovableVolume(
  generation: generation,
  fingerprint: 'fp-$generation',
  label: label,
  fsType: 'exfat',
  sizeBytes: 32000000000,
  status: status,
  mountPoint: '/run/media/segno/$generation-$label',
  writeBytesPerSecond: writeBytesPerSecond,
);

void main() {
  test('a drive being ejected, or ejected, is not offered', () {
    final mounted = _volume();
    expect(
      offeredDestinations([
        mounted,
        _volume(generation: 2, status: RemovableVolumeStatus.ejecting),
        _volume(generation: 3, status: RemovableVolumeStatus.ejected),
      ]),
      [mounted],
    );
  });

  test('a drive that cannot take the write says why', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    String? refusal(RemovableVolume volume, [int? required = 576000]) =>
        destinationRefusal(l10n, volume, required);

    expect(refusal(_volume(writeBytesPerSecond: 576000)), isNull);
    expect(
      refusal(_volume(writeBytesPerSecond: 575999)),
      l10n.saveToTooSlow('SEGNO USB'),
    );
    expect(refusal(_volume(writeBytesPerSecond: 1), null), isNull);
    // Still being measured is being checked, not fast enough.
    expect(
      refusal(_volume(writeBytesPerSecond: null)),
      l10n.saveToMeasuring('SEGNO USB'),
    );
    expect(
      refusal(_volume(status: RemovableVolumeStatus.readOnly)),
      l10n.storageUsbReadOnly('SEGNO USB'),
    );
    expect(
      refusal(_volume(status: RemovableVolumeStatus.unsupported)),
      l10n.saveToUnsupported('SEGNO USB'),
    );
  });
}
