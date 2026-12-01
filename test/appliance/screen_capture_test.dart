import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/appliance/screen_capture.dart';
import 'package:segno/visualizer/segno_screen.dart';

import '../helpers/helpers.dart';

/// The width and height a PNG's IHDR chunk declares.
({int width, int height}) _pngSize(List<int> png) {
  final header = ByteData.sublistView(Uint8List.fromList(png), 16, 24);
  return (width: header.getUint32(0), height: header.getUint32(4));
}

void main() {
  group('ScreenCapture', () {
    testWidgets('a request saves what the screen draws as a PNG', (
      tester,
    ) async {
      final requests = StreamController<void>.broadcast();
      addTearDown(requests.close);
      final saved = <({String screen, List<int> png})>[];
      await tester.pumpWidget(
        ScreenCapture(
          screen: SegnoScreen.readout,
          repository: testConsoleServices(
            captureRequests: requests.stream,
            saveCapture:
                ({
                  required screen,
                  required at,
                  required png,
                  required kept,
                }) async {
                  saved.add((screen: screen, png: png));
                  return '/capture/$screen.png';
                },
          ),
          child: const ColoredBox(color: Color(0xFF00FF00)),
        ),
      );

      requests.add(null);
      // The capture's continuations run in the test's fake zone and its
      // rendering in real time, so alternate the two until the PNG is
      // handed over.
      for (var i = 0; i < 500 && saved.isEmpty; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }

      expect(saved, hasLength(1));
      expect(saved.single.screen, 'readout');
      final png = saved.single.png;
      expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final physical = tester.view.physicalSize;
      expect(_pngSize(png), (
        width: physical.width.round(),
        height: physical.height.round(),
      ));
    });

    testWidgets('stops listening when it leaves the tree', (tester) async {
      final requests = StreamController<void>.broadcast();
      addTearDown(requests.close);
      await tester.pumpWidget(
        ScreenCapture(
          screen: SegnoScreen.main,
          repository: testConsoleServices(captureRequests: requests.stream),
          child: const SizedBox(),
        ),
      );
      expect(requests.hasListener, isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(requests.hasListener, isFalse);
    });
  });
}
