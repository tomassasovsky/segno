import 'dart:async';
import 'dart:io';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/ableton_preset_drives.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

/// The Ableton library reading a USB drive through the storage owner
/// (SEG-109): the scan is a read that gives way to the drive's eject.
void main() {
  late Directory internal;
  late Directory drive;
  late FakeUsbStorageClient usb;
  late StorageRepository storage;
  late AbletonLibraryRepository library;

  setUp(() {
    internal = Directory.systemTemp.createTempSync('segno-presets-');
    drive = Directory.systemTemp.createTempSync('segno-drive-');
    for (var i = 0; i < 3; i++) {
      File('${drive.path}/Instruments/Drift/Bass/$i.adv')
        ..createSync(recursive: true)
        ..writeAsBytesSync(const [1, 2, 3]);
    }
    usb = FakeUsbStorageClient(
      initial: [
        RemovableVolumeRecord(
          generation: 1,
          kname: 'sda1',
          fingerprint: 'stick',
          label: 'STICK',
          fsType: 'exfat',
          mountPoint: drive.path,
          sizeBytes: 32000000000,
          status: RemovableVolumeRecordStatus.mounted,
          readOnly: false,
          writeBytesPerSecond: 16777216,
        ),
      ],
    );
    storage = StorageRepository(
      guards: GuardRegistry(),
      client: usb,
      exportsRoot: () async => internal.path,
      volumeSpace: (_) => null,
      storageIo: const le.NativeStorageIo(),
    );
  });

  tearDown(() async {
    await library.dispose();
    await storage.dispose();
    internal.deleteSync(recursive: true);
    drive.deleteSync(recursive: true);
  });

  void build(PresetScan scan) {
    final drives = abletonPresetDrives(storage);
    library = AbletonLibraryRepository(
      scan: scan,
      internalRoot: () async => internal.path,
      drives: drives.drives,
      beginDriveRead: drives.beginDriveRead,
    );
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(done(), isTrue);
  }

  test('an eject asked for mid-scan is not refused: it stops the scan, '
      'waits for it to let go, then asks the helper to unmount', () async {
    final reading = Completer<void>();
    final atDrive = Completer<void>();
    var stoppedWhenResumed = false;
    build((
      root, {
      required stopped,
      stopRequested,
      filesRead,
      wavetablesInto,
      samplesInto,
      keepsRack,
    }) async {
      if (root.path == drive.path) {
        atDrive.complete();
        await reading.future;
        stoppedWhenResumed = stopped();
      }
      return await PresetLibrary.scan(
        root,
        stopped: stopped,
        stopRequested: stopRequested,
        filesRead: filesRead,
      );
    });
    await atDrive.future;
    expect(storage.readersOn(1).single.purpose, ReadPurpose.presetScan);
    expect(storage.leasesOn(const StorageDestination.removable(1)), isEmpty);

    final outcome = storage.eject(1);
    await pumpEventQueue();
    expect(usb.pendingRequests, isEmpty, reason: 'the scan still holds it');

    reading.complete();
    await until(() => usb.pendingRequests.isNotEmpty);
    expect(stoppedWhenResumed, isTrue);
    expect(storage.readersOn(1), isEmpty);
    expect(usb.pendingRequests, {'req-1': 1});
    usb.settleEject('req-1', ok: true);
    expect(await outcome, const EjectOutcome.safeToRemove());
    await until(() => !library.library.scanning);
    expect(library.library.devices, isEmpty);
  });

  test(
    'a finished scan lets the drive go, so an eject files at once',
    () async {
      var driveScans = 0;
      build((
        root, {
        required stopped,
        stopRequested,
        filesRead,
        wavetablesInto,
        samplesInto,
        keepsRack,
      }) async {
        final found = await PresetLibrary.scan(
          root,
          stopped: stopped,
          stopRequested: stopRequested,
          filesRead: filesRead,
        );
        if (root.path == drive.path) driveScans++;
        return found;
      });
      await until(() => driveScans == 1 && !library.library.scanning);
      expect(storage.readersOn(1), isEmpty);
      final outcome = storage.eject(1);
      await pumpEventQueue();
      expect(usb.pendingRequests, {'req-1': 1});
      usb.settleEject('req-1', ok: true);
      expect(await outcome, const EjectOutcome.safeToRemove());
    },
  );
}
