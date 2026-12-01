import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/l10n/l10n.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  group('pedalSwitchLabel', () {
    test('names a track switch by the channel its bank drives', () {
      expect(pedalSwitchLabel(l10n, PedalButton.track1, 0), 'Track 1');
      expect(pedalSwitchLabel(l10n, PedalButton.track4, 0), 'Track 4');
      expect(pedalSwitchLabel(l10n, PedalButton.track1, 1), 'Track 5');
      expect(pedalSwitchLabel(l10n, PedalButton.track4, 1), 'Track 8');
    });

    test('names a transport switch by its cap', () {
      expect(pedalSwitchLabel(l10n, PedalButton.recPlay, 1), 'REC / PLAY');
      expect(pedalSwitchLabel(l10n, PedalButton.clear, 0), 'CLEAR');
    });
  });

  group('pedalSwitchLegend', () {
    test('writes a track switch in capitals, by its bank', () {
      expect(pedalSwitchLegend(l10n, PedalButton.track2, 0), 'TRACK 2');
      expect(pedalSwitchLegend(l10n, PedalButton.track2, 1), 'TRACK 6');
    });

    test('writes a transport switch as its cap', () {
      expect(pedalSwitchLegend(l10n, PedalButton.stop, 1), 'STOP');
    });
  });

  test('externalJackName names each CTRL jack', () {
    expect(externalJackName(l10n, PedalCtrlJack.ctrl1), 'CTRL 1');
    expect(externalJackName(l10n, PedalCtrlJack.ctrl2), 'CTRL 2');
  });
}
