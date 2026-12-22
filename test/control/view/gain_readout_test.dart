import 'package:flutter_test/flutter_test.dart';
import 'package:segno/control/view/gain_readout.dart';

void main() {
  group('gainReadout', () {
    test('unity is 0.0 dB, not 1.0', () {
      expect(gainReadout(1), '0.0 dB');
    });

    test('the ceiling is +6.0 dB', () {
      expect(gainReadout(2), '+6.0 dB');
    });

    test('attenuation carries a real minus, not a hyphen', () {
      final quiet = gainReadout(0.5);
      expect(quiet, '−6.0 dB');
      expect(quiet.startsWith('−'), isTrue);
    });

    test('silence is −∞ rather than a very large number', () {
      expect(gainReadout(0), '−∞');
      expect(gainReadout(0.0005), '−∞');
    });

    test('the epsilon around unity reads flat', () {
      expect(gainReadout(1.001), '0.0 dB');
      expect(gainReadout(0.999), '0.0 dB');
    });
  });
}
