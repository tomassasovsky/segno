import 'package:instrument_repository/instrument_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// The drives the Ableton library reads (SEG-109), from [storage]: every
/// readable USB drive on each change (one being ejected is not readable,
/// so it leaves the list), and the read the library takes of one. That
/// read gives way to the drive's eject ([YieldingRead]): the eject asks the
/// walk to stop and waits for it to let go before it unmounts, so the scan
/// never makes an eject fail as busy.
({Stream<List<DrivePresets>> drives, BeginPresetDriveRead beginDriveRead})
abletonPresetDrives(StorageRepository storage) => (
  drives: storage.volumes.map(
    (volumes) => [
      for (final volume in volumes)
        if (volume.readable)
          DrivePresets(
            generation: volume.generation,
            label: volume.label,
            path: volume.mountPoint!,
          ),
    ],
  ),
  beginDriveRead: (generation) {
    final read = storage.beginYieldingRead(generation, ReadPurpose.presetScan);
    return read == null
        ? null
        : (stopRequested: read.stopRequested, release: read.release);
  },
);
