import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  group('levelText', () {
    test('prints decibels with a sign and one decimal', () {
      expect(levelText(l10n, 1), '0.0 dB');
      expect(levelText(l10n, 0.996), '0.0 dB');
      expect(levelText(l10n, 0.5), '−6.0 dB');
      expect(levelText(l10n, mixerGainAt(1)), '+6.0 dB');
    });

    test('says that silence is off', () {
      expect(levelText(l10n, mixerGainAt(0)), 'Off');
      expect(levelText(l10n, 0.001), 'Off');
      expect(levelText(l10n, 0.0011), '−59.2 dB');
    });
  });

  group('panText', () {
    test('says the side and how far', () {
      expect(panText(l10n, -0.32), 'L32');
      expect(panText(l10n, 1), 'R100');
    });

    test('says the centre for what rounds to it', () {
      expect(panText(l10n, 0), 'Centre');
      expect(panText(l10n, -0.004), 'Centre');
      expect(panText(l10n, 0.005), 'R1');
    });
  });
}
