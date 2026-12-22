import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  group('editLevelText', () {
    test('reads a gain in dB with its sign', () {
      expect(editLevelText(l10n, 1), '0.0 dB');
      expect(editLevelText(l10n, 1.4), '+2.9 dB');
      expect(editLevelText(l10n, 0.5), '-6.0 dB');
      expect(editLevelText(l10n, 0), '-∞ dB');
    });
  });

  group('editPanText', () {
    test('reads the centre, left and right', () {
      expect(editPanText(l10n, 0), 'Centre');
      expect(editPanText(l10n, -0.3), '30% L');
      expect(editPanText(l10n, 0.5), '50% R');
    });
  });

  group('editOutputMasks', () {
    test('steps through each output alone, then all of them', () {
      expect(editOutputMasks(buses: 2, channels: 4), [0x3, 0xC, 0xF]);
      expect(editOutputMasks(buses: 1, channels: 2), [0x3]);
      expect(editOutputMasks(buses: 0, channels: 0), isEmpty);
    });
  });

  group('fxCanTest', () {
    test('an input always, the outputs never, a track once it has sound', () {
      const rig = LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 1),
        ],
      );
      expect(fxCanTest(rig, const FxAddress(stage: FxStage.input)), isTrue);
      expect(fxCanTest(rig, const FxAddress(stage: FxStage.output)), isFalse);
      expect(fxCanTest(rig, const FxAddress(stage: FxStage.track)), isTrue);
      expect(
        fxCanTest(rig, const FxAddress(stage: FxStage.track, index: 1)),
        isFalse,
      );
    });
  });
}
