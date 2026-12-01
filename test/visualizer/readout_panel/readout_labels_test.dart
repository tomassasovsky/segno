import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/visualizer/readout_panel/readout_labels.dart';

void main() {
  group('readoutTrackLength (#1936)', () {
    final l10n = lookupAppLocalizations(const Locale('en'));

    test('a recording take reads its count', () {
      const toward = ReadoutTrack(
        channel: 0,
        name: '',
        state: 'recording',
        captureBar: 2,
        captureOfBars: 4,
      );
      expect(readoutTrackLength(l10n, toward), '2 / 4 bars');
      const free = ReadoutTrack(
        channel: 0,
        name: '',
        state: 'recording',
        captureSeconds: 7,
      );
      expect(readoutTrackLength(l10n, free), '0:07');
    });

    test('a finished take reads its bars, and none without them', () {
      const playing = ReadoutTrack(
        channel: 0,
        name: '',
        state: 'playing',
        bars: 4,
        captureBar: 9,
      );
      expect(readoutTrackLength(l10n, playing), '4 bars');
      expect(playing.captureCount, isNull);
      const empty = ReadoutTrack(channel: 0, name: '', state: 'empty');
      expect(readoutTrackLength(l10n, empty), isNull);
    });
  });
}
