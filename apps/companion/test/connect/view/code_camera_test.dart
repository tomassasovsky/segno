// The engine that reads stays with the test that first needs it, so this one
// gets a run of its own.
@Tags(['skip_very_good_optimization'])
library;

import 'package:companion/connect/view/code_camera.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/helpers.dart';
import '../test_camera.dart';

void main() {
  group(CodeCamera, () {
    testWidgets('reads the code of a console, once while it is in view, and '
        'lets the camera go', (tester) async {
      final camera = TestCamera()..install();
      addTearDown(camera.uninstall);
      // As long as one with three addresses.
      final code =
          'segno:pair?v=1&id=${'a1' * 32}&code=482913'
          '&at=192.168.100.120:7346&at=192.168.100.121:7346'
          '&at=segno.local:7346';
      final read = <String>[];
      await tester.pumpApp(CodeCamera(isFound: false, onCode: read.add));
      await camera.see(tester, code, isSeen: () => read.isNotEmpty);
      await camera.see(tester, code, isSeen: () => camera.frames > 20);
      expect(read, [code]);

      await tester.pumpWidget(const SizedBox());
      await camera.untilOff(tester);
    });
  });
}
