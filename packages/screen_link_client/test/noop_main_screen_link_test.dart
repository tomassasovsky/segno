import 'dart:typed_data';

import 'package:screen_link_client/screen_link_client.dart';
import 'package:test/test.dart';

void main() {
  test(
    'the link to no readout opens, draws nothing and reaches nothing',
    () async {
      final link = NoopMainScreenLink();
      expect(await link.open(), isTrue);
      await link.pushWaveform(Float32List(1), 0.5, 'Track');
      await link.pushReadout(const {'tsNum': 3});
      expect(await link.showCalibrationTarget((x: 0.5, y: 0.5)), isFalse);
      expect(
        await link.showCalibrationArea((left: 1, top: 2, right: 3, bottom: 4)),
        isFalse,
      );
      expect(await link.ping(), isFalse);
      await link.close();
      expect(await link.windowReady.isEmpty, isTrue);
      expect(await link.windowActivity.isEmpty, isTrue);
      expect(await link.calibrationTaps.isEmpty, isTrue);
      expect(await link.calibrationAreas.isEmpty, isTrue);
      expect(await link.calibrationAnswers.isEmpty, isTrue);
    },
  );
}
