import 'dart:async';
import 'dart:io';

import 'package:screen_capture_client/screen_capture_client.dart';
import 'package:screen_capture_client/src/screen_capture.dart'
    show screenCaptureDirectory, screenCaptureName, screenCapturesKept;
import 'package:test/test.dart';

List<String> _names(Directory dir) =>
    dir.listSync().map((e) => e.uri.pathSegments.last).toList()..sort();

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('screen-capture-'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('screenCaptureRequests', () {
    test('off the console it never asks', () async {
      expect(await screenCaptureRequests(appliance: false).isEmpty, isTrue);
    });

    test('on the console a SIGUSR1 to the process asks', () async {
      final asked = Completer<void>();
      final sub = screenCaptureRequests(appliance: true)
          .listen((_) => asked.complete());
      addTearDown(sub.cancel);
      // The listen above installed the handler, so this cannot end the
      // test process.
      Process.killPid(pid, ProcessSignal.sigusr1);
      await asked.future.timeout(const Duration(seconds: 5));
    }, skip: Platform.isWindows ? 'no SIGUSR1 on Windows' : null);
  });

  test('screenCaptureName is the screen and the UTC time', () {
    expect(
      screenCaptureName('readout', DateTime.utc(2026, 11, 3, 4, 5, 6, 7)),
      'readout-20261103T040506.007Z.png',
    );
  });

  group('saveScreenCapture', () {
    test('writes into /data/capture unless told otherwise', () {
      expect(screenCaptureDirectory, '/data/capture');
      expect(screenCapturesKept, 5);
    });

    test('creates the directory and writes the PNG', () async {
      final target = '${dir.path}/capture';
      final path = await saveScreenCapture(
        directory: target,
        screen: 'main',
        at: DateTime.utc(2026, 11, 3),
        png: [1, 2, 3],
      );
      expect(path, '$target/main-20261103T000000.000Z.png');
      expect(File(path).readAsBytesSync(), [1, 2, 3]);
      expect(_names(Directory(target)), ['main-20261103T000000.000Z.png']);
    });

    test("keeps that screen's newest captures and no other's", () async {
      File('${dir.path}/readout-20261101T000000.000Z.png')
          .writeAsBytesSync([0]);
      for (var minute = 0; minute < 4; minute++) {
        await saveScreenCapture(
          directory: dir.path,
          screen: 'main',
          at: DateTime.utc(2026, 11, 3, 12, minute),
          png: [minute],
          kept: 2,
        );
      }
      expect(_names(dir), [
        'main-20261103T120200.000Z.png',
        'main-20261103T120300.000Z.png',
        'readout-20261101T000000.000Z.png',
      ]);
    });

    test('keeps the new capture when the clock went back', () async {
      for (final day in [10, 11]) {
        File('${dir.path}/main-202611${day}T000000.000Z.png')
            .writeAsBytesSync([day]);
      }
      final path = await saveScreenCapture(
        directory: dir.path,
        screen: 'main',
        at: DateTime.utc(2026, 11, 3),
        png: [1],
        kept: 2,
      );
      expect(File(path).existsSync(), isTrue);
      expect(_names(dir), [
        'main-20261103T000000.000Z.png',
        'main-20261111T000000.000Z.png',
      ]);
    });

    test("deletes that screen's leftover partial writes", () async {
      File('${dir.path}/main-20261101T000000.000Z.png.part').createSync();
      File('${dir.path}/readout-20261101T000000.000Z.png.part').createSync();
      await saveScreenCapture(
        directory: dir.path,
        screen: 'main',
        at: DateTime.utc(2026, 11, 3),
        png: [1],
      );
      expect(_names(dir), [
        'main-20261103T000000.000Z.png',
        'readout-20261101T000000.000Z.png.part',
      ]);
    });

    test('a write that fails leaves no partial file and throws', () async {
      final target = '${dir.path}/capture';
      final path = '$target/main-20261103T000000.000Z.png';
      // A directory where the capture's name goes makes the rename fail.
      Directory(path).createSync(recursive: true);
      await expectLater(
        saveScreenCapture(
          directory: target,
          screen: 'main',
          at: DateTime.utc(2026, 11, 3),
          png: [1],
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(File('$path.part').existsSync(), isFalse);
    });
  });
}
