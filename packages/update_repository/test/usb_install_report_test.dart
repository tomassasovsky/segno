import 'package:flutter_test/flutter_test.dart';
import 'package:update_repository/update_repository.dart';

void main() {
  group('UpdateRepository between the two installs', () {
    test('passes each USB install report on, while it is reported', () {
      final updates = UpdateRepository(
        backend: const UnsupportedPlatformBackend(),
      );
      final reports = <UsbInstallReport>[];
      updates.usbInstallReports.listen(reports.add);
      updates
        ..reportUsbInstall(UsbInstallReport.started)
        ..reportUsbInstall(UsbInstallReport.staged)
        ..reportUsbInstall(UsbInstallReport.ended);
      expect(reports, [
        UsbInstallReport.started,
        UsbInstallReport.staged,
        UsbInstallReport.ended,
      ]);
    });

    test('holds whether the online flow is busy, idle at first', () {
      final updates = UpdateRepository(
        backend: const UnsupportedPlatformBackend(),
      );
      expect(updates.onlineInstallBusy, isFalse);
      updates.onlineInstallBusy = true;
      expect(updates.onlineInstallBusy, isTrue);
    });
  });
}
