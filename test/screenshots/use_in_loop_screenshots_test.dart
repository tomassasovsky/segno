@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/helpers.dart';
import '../helpers/save_audio_rig.dart';
import '../helpers/use_in_loop_rig.dart';

/// Images of Library > Audio's `Use in loop` (SEG-225), to compare with the
/// boards LibUse, LibImport and those beside them.
/// CI renders them into the `screenshots` artifact; nothing compares pixels.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  late Directory temp;
  late FakeDrive drive;

  setUp(() {
    WidgetsApp.debugAllowBannerOverride = false;
    temp = Directory.systemTemp.createTempSync('segno_use_in_loop_shots');
    drive = FakeDrive(
      '${temp.path}/usb',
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
    UseInLoopRig Function() build, {
    Future<void> Function(WidgetTester tester, UseInLoopRig rig)? then,
    bool sheet = true,
  }) {
    for (final locale in [null, const Locale('es')]) {
      testWidgets('$name ${locale ?? 'en'}', (tester) async {
        final rig = build();
        await withClock(Clock.fixed(DateTime(2026, 12, 21, 23, 30)), () async {
          await rig.pump(tester, storage: drive, locale: locale);
          if (sheet) await pressKey(tester, 'library_audio_use_in_loop');
          await then?.call(tester, rig);
        });
        await expectLater(
          find.byType(Navigator).first,
          matchesGoldenFile(
            'goldens/use_in_loop_${locale == null ? '' : 'es_'}$name.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }
  }

  void shootUsb(
    String name, {
    Future<void> Function(WidgetTester tester, UseInLoopRig rig)? then,
    bool empty = false,
    List<(String, DateTime)> imported = const [],
  }) {
    for (final locale in [null, const Locale('es')]) {
      testWidgets('usb $name ${locale ?? 'en'}', (tester) async {
        final rig = UseInLoopRig(taken: {0, 3}, bars: 4, bpm: 84)
          ..refuse = (timing) =>
              timing is FileTempoTiming ? TrackImportRefusal.otherTiming : null;
        await withClock(Clock.fixed(DateTime(2026, 12, 21, 23, 30)), () async {
          await rig.pumpOnUsb(
            tester,
            drive: drive,
            locale: locale,
            empty: empty,
            imported: imported,
          );
          await then?.call(tester, rig);
        });
        await expectLater(
          find.byType(Navigator).first,
          matchesGoldenFile(
            'goldens/library_usb_${locale == null ? '' : 'es_'}$name.png',
          ),
        );
        if (drive.hold case final hold? when !hold.isCompleted) {
          hold.complete();
          await tester.pumpAndSettle();
        }
      }, skip: !rendersScreenshots);
    }
  }

  /// A loop of 4 bars at 84 BPM on tracks 1 and 4, beside which a file cannot
  /// bring its own tempo.
  UseInLoopRig loop({double seconds = 8.3}) =>
      UseInLoopRig(taken: {0, 3}, bars: 4, bpm: 84, seconds: seconds)
        ..refuse = (timing) =>
            timing is FileTempoTiming ? TrackImportRefusal.otherTiming : null;

  /// Nothing recorded and no tempo.
  UseInLoopRig empty() => UseInLoopRig()
    ..refuse = (timing) => switch (timing) {
      AdaptTiming() => TrackImportRefusal.noTempo,
      FileTempoTiming(:final bars) when bars > 10 =>
        TrackImportRefusal.tempoRange,
      _ => null,
    };

  /// An external MIDI clock at 84 BPM, refusing to adapt with [adapt].
  UseInLoopRig clock({TrackImportRefusal? adapt}) =>
      UseInLoopRig(taken: {0, 3}, bars: 4, bpm: 84)
        ..refuse = (timing) =>
            timing is AdaptTiming ? adapt : TrackImportRefusal.externalClock;

  Future<void> intoBoom(WidgetTester tester) =>
      pressKey(tester, 'use_in_loop_track_1');

  Future<void> adapt(WidgetTester tester) async {
    await intoBoom(tester);
    await pressKey(tester, 'use_in_loop_adapt');
  }

  Future<void> steps(WidgetTester tester, String key, int count) async {
    for (var i = 0; i < count; i++) {
      await pressKey(tester, key);
    }
  }

  // The button (LibUse).
  shoot('button', loop, sheet: false);

  // The sheet beside a loop (LibImport, LibImportTrack, LibImportAdapt).
  shoot('open', loop);
  shoot('track', loop, then: (tester, _) => intoBoom(tester));
  shoot(
    'adapt',
    loop,
    then: (tester, _) async {
      await adapt(tester);
      await pressKey(tester, 'use_in_loop_confirm');
    },
  );

  // Over an empty rig (LibImportBars, LibImportBarsSet, LibImportRange).
  shoot('bars', empty);
  shoot(
    'bars_set',
    empty,
    then: (tester, _) => pressKey(tester, 'use_in_loop_confirm'),
  );
  shoot(
    'range',
    empty,
    then: (tester, _) async {
      await steps(tester, 'use_in_loop_more', 8);
      await pressKey(tester, 'use_in_loop_confirm');
    },
  );

  // Refusals (LibImportFar, LibImportLong, LibImportMax, LibImportFull).
  shoot(
    'far',
    () => loop()
      ..refuse = (timing) => switch (timing) {
        FileTempoTiming() => TrackImportRefusal.otherTiming,
        AdaptTiming(bars: 1) => TrackImportRefusal.tooFar,
        _ => null,
      },
    then: (tester, _) async {
      await adapt(tester);
      await steps(tester, 'use_in_loop_fewer', 3);
      await pressKey(tester, 'use_in_loop_confirm');
    },
  );
  shoot(
    'long',
    () => loop(seconds: 12.4)
      ..refuse = (timing) => switch (timing) {
        FileTempoTiming() => TrackImportRefusal.otherTiming,
        UnchangedTiming() => TrackImportRefusal.longerThanLoop,
        AdaptTiming(:final bars) =>
          bars > 4 ? TrackImportRefusal.longerThanLoop : null,
      },
    then: (tester, _) => intoBoom(tester),
  );
  shoot('max', () => loop(seconds: 83), then: (tester, _) => intoBoom(tester));
  shoot(
    'full',
    () => UseInLoopRig(
      taken: {for (var track = 0; track < 8; track++) track},
      bars: 4,
      bpm: 84,
    )..refuse = loop().refuse,
  );

  // Under an external MIDI clock (LibImportClock, LibImportClockWait).
  shoot(
    'clock',
    clock,
    then: (tester, _) async {
      await intoBoom(tester);
      await pressKey(tester, 'use_in_loop_confirm');
    },
  );
  shoot(
    'clock_wait',
    () => clock(adapt: TrackImportRefusal.clockNotSynced),
    then: (tester, _) async {
      await intoBoom(tester);
      await pressKey(tester, 'use_in_loop_confirm');
    },
  );

  // The foot (LibUseLoading, LibUseLoaded, LibUseFailed).
  Future<void> load(WidgetTester tester, UseInLoopRig rig) async {
    await intoBoom(tester);
    await pressKey(tester, 'use_in_loop_load');
    rig.onProgress(0.6);
    await tester.pumpAndSettle();
  }

  shoot('loading', loop, then: load);
  for (final (name, outcome) in [
    ('loaded', const TrackImportLanded()),
    ('failed', const TrackImportFailed(EngineResult.invalid)),
  ]) {
    shoot(
      name,
      loop,
      then: (tester, rig) async {
        await load(tester, rig);
        rig.import.complete(outcome);
        await tester.pumpAndSettle();
      },
    );
  }

  // A file on a USB drive.
  shootUsb(
    'list',
    then: (tester, rig) => rig.selectOnUsb(tester, drive, 'Groove idea.mp3'),
  );
  shootUsb(
    'sheet',
    then: (tester, rig) async {
      await rig.selectOnUsb(tester, drive, 'Groove idea.mp3');
      await pressKey(tester, 'library_audio_main');
      await intoBoom(tester);
    },
  );
  shootUsb(
    'copying',
    then: (tester, rig) async {
      drive
        ..hold = Completer<void>()
        ..heldAt = 38;
      await rig.loadFromUsb(tester, drive);
    },
  );
  shootUsb(
    'loading',
    then: (tester, rig) async {
      await rig.loadFromUsb(tester, drive);
      rig.onProgress(0.6);
      await tester.pumpAndSettle();
    },
  );
  shootUsb('empty', empty: true);
  shootUsb(
    'pulled',
    then: (tester, rig) async {
      drive.hold = Completer<void>();
      await rig.loadFromUsb(tester, drive);
      drive
        ..present = false
        ..announce()
        ..hold!.complete();
      await tester.pumpAndSettle();
    },
  );
  shootUsb(
    'imported',
    imported: [
      ('Strings pad.wav', DateTime(2026, 12, 14, 18)),
      ('Groove idea.mp3', DateTime(2026, 12, 21, 23, 12)),
      ('Clave 96.wav', DateTime(2026, 12, 20, 20)),
    ],
    then: (tester, rig) async {
      await pressKey(tester, 'library_audio_folder_imported');
      await tester.tap(find.text('Groove idea.mp3'));
      await tester.pumpAndSettle();
    },
  );
  shootUsb(
    'pulled_take',
    then: (tester, rig) async {
      drive.hold = Completer<void>();
      await rig.loadFromUsb(tester, drive);
      await pressKey(tester, 'library_audio_folder_performances');
      await pressKey(tester, 'library_audio_row_${rig.take.path}');
      drive
        ..present = false
        ..announce()
        ..hold!.complete();
      await tester.pumpAndSettle();
    },
  );
}
