import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:screen_link_client/screen_link_client.dart';

void main() {
  test(
    'the link to no readout opens, draws nothing and reaches nothing',
    () async {
      final link = NoopMainScreenLink();
      expect(await link.open(), isTrue);
      await link.pushWaveform(Float32List(1), 0.5, 'Track');
      await link.pushReadout(const {'tsNum': 3});
      link.showRefusal('tempoClearLocked');
      expect(await link.showCalibrationTarget((x: 0.5, y: 0.5)), isFalse);
      expect(await link.ping(), isFalse);
      await link.close();
      expect(link.onWindowReady, isNull);
    },
  );
}
