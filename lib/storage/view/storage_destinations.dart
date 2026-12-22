import 'package:segno/l10n/l10n.dart';
import 'package:storage_repository/storage_repository.dart';

/// The drives a destination choice offers: every volume but one being
/// ejected or already ejected.
List<RemovableVolume> offeredDestinations(List<RemovableVolume> volumes) => [
  for (final volume in volumes)
    if (volume.status != RemovableVolumeStatus.ejecting &&
        volume.status != RemovableVolumeStatus.ejected)
      volume,
];

/// A drive's name: its label, or `Unnamed drive`.
String volumeLabel(AppLocalizations l10n, RemovableVolume volume) =>
    volume.label.isEmpty ? l10n.storageUsbUnnamed : volume.label;

/// Why [volume] cannot take a write that needs [requiredBytesPerSecond]
/// (read-only, not supported, still being measured, too slow), or null when
/// it can. Null [requiredBytesPerSecond]: no rate requirement.
String? destinationRefusal(
  AppLocalizations l10n,
  RemovableVolume volume,
  int? requiredBytesPerSecond,
) {
  final label = volumeLabel(l10n, volume);
  final required = requiredBytesPerSecond;
  final measured = volume.writeBytesPerSecond;
  return switch (volume.status) {
    RemovableVolumeStatus.readOnly => l10n.storageUsbReadOnly(label),
    RemovableVolumeStatus.unsupported ||
    RemovableVolumeStatus.mountFailed => l10n.saveToUnsupported(label),
    RemovableVolumeStatus.mounted when required != null && measured == null =>
      l10n.saveToMeasuring(label),
    RemovableVolumeStatus.mounted
        when required != null && measured! < required =>
      l10n.saveToTooSlow(label),
    _ => null,
  };
}
