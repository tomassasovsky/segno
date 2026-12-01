import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The readout is a second engine in the main screen's process. The power
/// button belongs to the main screen alone, which opens its reader once and
/// answers its presses.
void main() {
  test("the readout screen's own code never reads the power key", () {
    for (final path in [
      'lib/visualizer/readout_screen.dart',
      'lib/visualizer/waveform_window.dart',
      'lib/visualizer/cubit/readout_screen_cubit.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, isNot(contains('PowerKey')), reason: path);
      expect(source, isNot(contains('powerKey')), reason: path);
      expect(source, isNot(contains('pwr_button')), reason: path);
      expect(source, isNot(contains('evdev')), reason: path);
    }
  });

  test("the composition root's readout branch opens no power key", () {
    final source = File('lib/app/run_segno.dart').readAsStringSync();
    final start = source.indexOf('if (screen == SegnoScreen.readout) {');
    expect(start, isNot(-1), reason: 'the readout branch moved');
    final end = source.indexOf('return;', start);
    final branch = source.substring(start, end);
    expect(branch, contains('runReadoutScreen('));
    expect(branch, isNot(contains('powerKey')));
    expect(branch, isNot(contains('openPowerKeySource')));
    // And the main screen opens it after that branch has returned.
    expect(source.indexOf('openPowerKeySource('), greaterThan(end));
  });
}
