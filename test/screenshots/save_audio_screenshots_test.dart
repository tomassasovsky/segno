@Tags(['screenshots'])
library;

import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/helpers.dart';
import '../helpers/save_audio_rig.dart';

/// Renders Library > Audio > Save audio and its list (#1202), in English and
/// Spanish. CI renders them into the `screenshots` artifact; nothing compares
/// pixels.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  late Directory temp;
  late FakeDrive drive;

  setUp(() {
    WidgetsApp.debugAllowBannerOverride = false;
    temp = Directory.systemTemp.createTempSync('segno_save_shots');
    drive = FakeDrive(
      temp.path,
      storageIo: FakeStorageIo(),
      label: 'SEGNO USB',
    );
  });

  tearDown(() async {
    WidgetsApp.debugAllowBannerOverride = true;
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  void shoot(
    String name,
    Future<void> Function(WidgetTester tester, SaveAudioRig rig) body, {
    LooperState? looper,
    int seconds = 16,
  }) {
    for (final language in ['en', 'es']) {
      testWidgets('${name}_$language', (tester) async {
        final rig = SaveAudioRig(rig: looper)
          ..files = [
            SaveAudioRig.file('Evening loop', seconds: seconds),
            SaveAudioRig.file('Evening loop, no voice', seconds: 32),
            SaveAudioRig.file(
              'Ambient set',
              seconds: 96,
              at: DateTime(2026, 12, 14, 20),
            ),
          ];
        await withClock(Clock.fixed(DateTime(2026, 12, 22, 12)), () async {
          await rig.pump(tester, storage: drive, locale: Locale(language));
          await body(tester, rig);
        });
        await expectLater(
          find.byType(Navigator).first,
          matchesGoldenFile('goldens/save_audio_${name}_$language.png'),
        );
        if (!rig.outcome.isCompleted) {
          rig.outcome.complete(const RenderOutcome(result: EngineResult.ok));
          await tester.pumpAndSettle();
        }
      }, skip: !rendersScreenshots);
    }
  }

  shoot('list', (tester, rig) async {
    await pressKey(tester, 'library_audio_folder_saved');
    await pressKey(tester, 'library_audio_row_/saved/Evening loop.wav');
  });

  shoot('backing_loaded', (tester, rig) async {
    await pressKey(tester, 'library_audio_folder_saved');
    await pressKey(tester, 'library_audio_row_/saved/Evening loop.wav');
    await pressKey(tester, 'library_audio_use_as_backing');
  });

  shoot('backing_too_long', seconds: 15 * 60 + 1, (tester, rig) async {
    await pressKey(tester, 'library_audio_folder_saved');
    await pressKey(tester, 'library_audio_row_/saved/Evening loop.wav');
    await pressKey(tester, 'library_audio_use_as_backing');
  });

  shoot('sheet', (tester, rig) => pressKey(tester, 'library_save_audio'));

  shoot('chosen', (tester, rig) async {
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_track_1');
    await pressKey(tester, 'save_audio_longer');
    await pressKey(tester, 'save_audio_tails_cut');
    await pressKey(tester, 'save_audio_mix_fx');
  });

  shoot('none', (tester, rig) async {
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_all');
  });

  shoot('warnings', looper: SaveAudioRig.recordedRig(speed: SpeedFactor.half), (
    tester,
    rig,
  ) async {
    final measure = rig.measure;
    rig.measure = (render) {
      final plan = measure(render).plan!;
      return (
        result: EngineResult.ok,
        plan: SelectedRenderPlan(
          frames: plan.frames,
          seconds: plan.seconds,
          commonCycle: plan.commonCycle,
          bars: plan.bars,
          beats: plan.beats,
          pluginTracks: const {0, 3},
          fadedTracks: const {1},
          onceCutTracks: const {2},
        ),
      );
    };
    await pressKey(tester, 'library_save_audio');
  });

  shoot('no_cycle', (tester, rig) async {
    final measure = rig.measure;
    rig.measure = (render) => render.sources.length > 1
        ? (result: EngineResult.noCommonCycle, plan: null)
        : measure(render);
    await pressKey(tester, 'library_save_audio');
  });

  shoot('saving', (tester, rig) async {
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_start');
    rig.progress.add(
      const RenderProgress(phase: RenderPhase.rendering, permille: 420),
    );
    await tester.pumpAndSettle();
  });

  shoot('failed', (tester, rig) async {
    await pressKey(tester, 'library_save_audio');
    rig.outcome.complete(
      const RenderOutcome(result: EngineResult.tracksChanged),
    );
    await pressKey(tester, 'save_audio_start');
  });

  shoot('name', (tester, rig) async {
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_name');
  });
}
