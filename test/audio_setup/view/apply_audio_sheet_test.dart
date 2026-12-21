import 'package:flutter_test/flutter_test.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/view/apply_audio_sheet.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/l10n/l10n.dart';

void main() {
  final AppLocalizations l10n = AppLocalizationsEn();

  const running = AudioSetupState(
    sampleRate: 44100,
    bufferFrames: 128,
    maxLoopMinutes: 1,
  );

  AudioSetupState drafted(AudioDraft Function(AudioDraft) edit) =>
      running.copyWith(draft: edit(AudioDraft.of(running)));

  group('audioSettingChanges', () {
    test('is empty without a draft', () {
      expect(audioSettingChanges(l10n, running), isEmpty);
    });

    test('lists the buffer and the loop as the AudioApply board draws them, '
        'the old number without its unit', () {
      final changes = audioSettingChanges(
        l10n,
        drafted((d) => d.copyWith(bufferFrames: 64, maxLoopMinutes: 4)),
      );
      expect(changes, [
        (label: 'Buffer size', was: '128', now: '64 samples'),
        (label: 'Longest loop', was: '1 min', now: '4 min'),
      ]);
    });

    test('lists the sample rate in kHz', () {
      final changes = audioSettingChanges(
        l10n,
        drafted((d) => d.copyWith(sampleRate: 48000)),
      );
      expect(changes, [(label: 'Sample rate', was: '44.1', now: '48 kHz')]);
    });

    test('names the system default when no interface is pinned', () {
      final changes = audioSettingChanges(
        l10n,
        drafted((d) => d.copyWith(playbackDeviceId: 'hw:2')),
      );
      expect(changes.single.label, 'Audio interface');
      expect(changes.single.was, l10n.systemDefault);
    });
  });
}
