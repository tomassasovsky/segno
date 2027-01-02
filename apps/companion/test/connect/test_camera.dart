import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:zx_camera/testing.dart';
import 'package:zx_camera/zx_camera.dart';

/// The camera of a device in a test. It works in real time, not in the test's.
class TestCamera {
  final ZxFakeCameras _cameras = ZxFakeCameras();

  void install() => _cameras.install();

  void uninstall() => _cameras.uninstall();

  /// The player does not let the app use it.
  void forbid() => _cameras
    ..permission = ZxCameraPermission.denied
    ..answer = ZxCameraPermission.denied;

  void takeAway() => _cameras.devices = [];

  void breakDown() =>
      _cameras.openError = const ZxCameraException(ZxCameraErrorCode.failed);

  /// How many pictures it took.
  int frames = 0;

  /// Whether it is on.
  bool get isOn => _cameras.makesFrames;

  /// Opens the page with the camera, and waits until that says how it went.
  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('Scan the code'));
    await tester.pump();
    final scanner = tester
        .widget<BarcodeScanner>(find.byType(BarcodeScanner))
        .controller!;
    await _until(
      tester,
      () => scanner.value.status == ScannerStatus.error || isOn,
    );
    await tester.pump();
  }

  /// Holds a QR code that says [text] before the camera, until [isSeen].
  Future<void> see(
    WidgetTester tester,
    String text, {
    required bool Function() isSeen,
  }) async {
    final frame = (await tester.runAsync(() => _frameOf(text)))!;
    await _until(tester, () {
      if (isSeen()) return true;
      if (isOn) {
        _cameras.submit(frame);
        frames++;
      }
      return false;
    });
  }

  /// Waits until it is off. That takes a moment after the page is gone.
  Future<void> untilOff(WidgetTester tester) => _until(tester, () => !isOn);

  static Future<void> _until(WidgetTester tester, bool Function() isSo) async {
    for (var wait = 0; wait < 250; wait++) {
      if (isSo()) return;
      const moment = Duration(milliseconds: 20);
      await tester.runAsync(() => Future<void>.delayed(moment));
      await tester.pump(moment);
    }
    fail('The camera did not get there in five seconds.');
  }

  static Future<ZxFrame> _frameOf(String text) async {
    const width = 1280;
    const height = 720;
    final code = await const BarcodeWriter(BarcodeFormat.qrCode)
        .toImage(text, size: 480);
    final gray = Uint8List(width * height)..fillRange(0, width * height, 0xFF);
    for (var y = 0; y < code.height; y++) {
      for (var x = 0; x < code.width; x++) {
        gray[(120 + y) * width + 400 + x] = code.pixels[y * code.width + x];
      }
    }
    return ZxFrame(
      format: ZxPixelFormat.gray,
      geometry: const ZxFrameGeometry(
        width: width,
        height: height,
        rotation: 90,
      ),
      planes: [
        ZxPlane(bytes: gray, width: width, height: height, bytesPerRow: width),
      ],
    );
  }
}
