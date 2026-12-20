import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:test/test.dart';

import 'helpers/fixtures.dart';

void main() {
  test('reads the markers from the start to the end', () {
    expect(LiveSampleMarkers.decode(asd([0, 120, 1390], tail: [9, 9])), [
      0,
      120,
      1390,
    ]);
    expect(LiveSampleMarkers.decode(asd([])), isEmpty);
  });

  test('refuses a file that is not a marker list it reads', () {
    expect(LiveSampleMarkers.decode(Uint8List(5)), isNull);
    expect(LiveSampleMarkers.decode(Uint8List(6)), isNull);
    final other = asd([0, 1])..[1] = 0x48;
    expect(LiveSampleMarkers.decode(other), isNull);
    expect(LiveSampleMarkers.decode(asd([0, 1], count: 3)), isNull);
    expect(LiveSampleMarkers.decode(asd([0, 1], count: -1)), isNull);
    expect(LiveSampleMarkers.decode(asd([-1, 4])), isNull);
    expect(LiveSampleMarkers.decode(asd([0, 9, 4])), isNull);
  });
}
