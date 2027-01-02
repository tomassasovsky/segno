import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/view/use_in_loop_sheet.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';
import '../../helpers/save_audio_rig.dart';
import '../../helpers/use_in_loop_rig.dart';

void main() {
  group(UseInLoopSheet, () {
    late AppLocalizations l10n;
    late Directory temp;
    late FakeDrive drive;

    setUpAll(() async {
      await loadScreenshotFonts();
      l10n = await AppLocalizations.delegate.load(const Locale('en'));
    });

    setUp(() {
      temp = Directory.systemTemp.createTempSync('segno_use_in_loop');
      drive = FakeDrive(temp.path, storageIo: FakeStorageIo());
    });

    tearDown(() async {
      await drive.close();
      temp.deleteSync(recursive: true);
    });

    /// Opens the sheet on [rig]'s performance.
    Future<void> open(WidgetTester tester, UseInLoopRig rig) async {
      await rig.pump(tester, storage: drive);
      await pressKey(tester, 'library_audio_use_in_loop');
    }

    UseInLoopRig loop() => UseInLoopRig(taken: {0, 3}, bars: 4, bpm: 84);

    /// Starts a load of the file, unchanged, into the second track.
    Future<void> load(WidgetTester tester, UseInLoopRig rig) async {
      await open(tester, rig);
      await pressKey(tester, 'use_in_loop_track_1');
      await pressKey(tester, 'use_in_loop_load');
    }

    bool canLoad(WidgetTester tester) =>
        tester
            .widget<SetupMorphButton>(find.byKey(const Key('use_in_loop_load')))
            .onTap !=
        null;

    String textOf(WidgetTester tester, String key) =>
        tester.widget<AppText>(find.byKey(Key(key))).data!;

    VerificationResult verifyImport(UseInLoopRig rig) => verify(
      () => rig.looper.importIntoTrack(
        captureAny(),
        captureAny(),
        track: captureAny(named: 'track'),
        cancelled: any(named: 'cancelled'),
        onProgress: any(named: 'onProgress'),
      ),
    );

    testWidgets('loads the file adapted once its bars are confirmed', (
      tester,
    ) async {
      final rig = loop();
      await open(tester, rig);
      await pressKey(tester, 'use_in_loop_track_1');
      await pressKey(tester, 'use_in_loop_adapt');

      expect(canLoad(tester), isFalse);
      expect(textOf(tester, 'use_in_loop_line'), l10n.useInLoopConfirmToLoad);

      await pressKey(tester, 'use_in_loop_more');
      await pressKey(tester, 'use_in_loop_confirm');
      await pressKey(tester, 'use_in_loop_load');

      expect(find.byType(UseInLoopSheet), findsNothing);
      expect(verifyImport(rig).captured, [
        const TrackImportFile(
          path: '/takes/Groove idea, take 1/master-001.wav',
          sampleRate: 48000,
          frames: 398400,
        ),
        const AdaptTiming(bars: 5),
        1,
      ]);
    });

    testWidgets('Load ends Listen', (tester) async {
      final rig = loop();
      final audition = Completer<AuditionStart>();
      when(
        () => rig.performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer((_) => audition.future);
      await open(tester, rig);
      await pressKey(tester, 'use_in_loop_listen');
      final wanted =
          verify(
                () => rig.performance.startAudition(
                  any(),
                  stillWanted: captureAny(named: 'stillWanted'),
                ),
              ).captured.single
              as bool Function();
      expect(wanted(), isTrue);

      await pressKey(tester, 'use_in_loop_track_1');
      await pressKey(tester, 'use_in_loop_load');

      expect(wanted(), isFalse);
    });

    testWidgets('why Listen did not start gives way to the next choice', (
      tester,
    ) async {
      final rig = loop();
      when(
        () => rig.performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(result: EngineResult.alreadyRunning),
      );
      await rig.pump(tester, storage: drive);
      await pressKey(tester, 'library_audio_preview');
      expect(find.text(l10n.libraryListenRecording), findsOneWidget);

      await pressKey(tester, 'library_audio_use_in_loop');
      expect(textOf(tester, 'use_in_loop_line'), l10n.useInLoopChooseTrack);

      await pressKey(tester, 'use_in_loop_listen');
      expect(textOf(tester, 'use_in_loop_line'), l10n.libraryListenRecording);

      await pressKey(tester, 'use_in_loop_track_1');
      expect(textOf(tester, 'use_in_loop_line'), l10n.useInLoopLoadsStopped);
    });

    testWidgets('Cancel closes it and loads nothing', (tester) async {
      final rig = loop();
      await open(tester, rig);
      await pressKey(tester, 'use_in_loop_track_1');
      await pressKey(tester, 'use_in_loop_cancel');

      expect(find.byType(UseInLoopSheet), findsNothing);
      verifyNever(
        () => rig.looper.importIntoTrack(
          any(),
          any(),
          track: any(named: 'track'),
          cancelled: any(named: 'cancelled'),
          onProgress: any(named: 'onProgress'),
        ),
      );
    });

    testWidgets('a take of no known sample rate cannot be used', (
      tester,
    ) async {
      await UseInLoopRig(sampleRate: 0).pump(tester, storage: drive);

      final button = tester.widget<SetupButton>(
        find.byKey(const Key('library_audio_use_in_loop')),
      );
      expect(button.onTap, isNull);
    });

    testWidgets('a track with audio cannot be chosen', (tester) async {
      await open(tester, loop());
      await pressKey(tester, 'use_in_loop_track_0');

      expect(canLoad(tester), isFalse);
      expect(textOf(tester, 'use_in_loop_line'), l10n.useInLoopChooseTrack);
    });

    testWidgets('with no empty track it says to clear one', (tester) async {
      await open(
        tester,
        UseInLoopRig(
          taken: {for (var track = 0; track < 8; track++) track},
          bars: 4,
          bpm: 84,
        ),
      );

      expect(find.text(l10n.useInLoopTracksFull), findsOneWidget);
      expect(canLoad(tester), isFalse);
    });

    testWidgets('the bars wait while the file is left unchanged', (
      tester,
    ) async {
      await open(tester, loop());
      await tester.tap(
        find.byKey(const Key('use_in_loop_more')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      expect(textOf(tester, 'use_in_loop_bars'), '4');
    });

    testWidgets('the file tempo is shown once the bars are confirmed', (
      tester,
    ) async {
      await open(tester, UseInLoopRig());
      expect(textOf(tester, 'use_in_loop_file_bpm'), l10n.useInLoopBpmUnknown);

      await pressKey(tester, 'use_in_loop_confirm');

      expect(
        textOf(tester, 'use_in_loop_file_bpm'),
        l10n.useInLoopBpmValue('115.7'),
      );
      expect(
        textOf(tester, 'use_in_loop_line'),
        l10n.useInLoopBecomesLoop(4, '115.7'),
      );
    });

    testWidgets('an adapted file says how long it becomes', (tester) async {
      await open(tester, loop());
      await pressKey(tester, 'use_in_loop_track_1');
      await pressKey(tester, 'use_in_loop_adapt');
      await pressKey(tester, 'use_in_loop_confirm');

      // 4 bars of 4 beats at 84 BPM.
      expect(
        textOf(tester, 'use_in_loop_line'),
        l10n.useInLoopBecomes('0:11', 4, '84'),
      );
    });

    testWidgets('under a MIDI clock the file adapts to it', (tester) async {
      final rig = loop()
        ..refuse = (timing) =>
            timing is AdaptTiming ? null : TrackImportRefusal.externalClock;
      await open(tester, rig);

      expect(find.text(l10n.useInLoopRigClock), findsOneWidget);
      expect(find.text(l10n.useInLoopAdaptClock('84')), findsOneWidget);
      expect(find.text(l10n.useInLoopNotUnderClock), findsNWidgets(2));
    });

    testWidgets('a timing the rig refuses says why', (tester) async {
      final rig = loop();
      await open(tester, rig);

      for (final (refusal, text) in [
        (TrackImportRefusal.notRunning, l10n.useInLoopNoDevice),
        (TrackImportRefusal.externalClock, l10n.useInLoopNotUnderClock),
        (TrackImportRefusal.clockNotSynced, l10n.useInLoopClockWaiting),
        (TrackImportRefusal.loopRecording, l10n.useInLoopLoopRecording),
        (TrackImportRefusal.otherTiming, l10n.useInLoopFileTempoOthers),
        (TrackImportRefusal.noTempo, l10n.useInLoopAdaptNoTempo),
        (TrackImportRefusal.longerThanLoop, l10n.useInLoopTooLongFor(4)),
      ]) {
        rig.refuse = (timing) => timing is UnchangedTiming ? refusal : null;
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump();

        expect(
          find.descendant(
            of: find.byKey(const Key('use_in_loop_unchanged')),
            matching: find.text(text),
          ),
          findsOneWidget,
          reason: '$refusal',
        );
      }
    });

    testWidgets('a bar count that does not fit says why', (tester) async {
      final rig = loop();
      await open(tester, rig);
      await pressKey(tester, 'use_in_loop_adapt');

      for (final (refusal, text) in [
        (TrackImportRefusal.tooFar, l10n.useInLoopAdaptTooFar('84')),
        (
          TrackImportRefusal.overMaximum,
          l10n.useInLoopOverMaximum(l10n.maxLoopMinutes(1)),
        ),
      ]) {
        rig.refuse = (timing) => timing is AdaptTiming ? refusal : null;
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump();

        expect(find.text(text), findsOneWidget, reason: '$refusal');
      }
    });

    testWidgets('a tempo no loop can have says so', (tester) async {
      final rig = UseInLoopRig();
      await open(tester, rig);
      rig.refuse = (timing) =>
          timing is FileTempoTiming ? TrackImportRefusal.tempoRange : null;
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();

      expect(find.text(l10n.useInLoopFileTempoRange), findsOneWidget);
    });

    testWidgets('a screen reader can choose a track, and the bars only when '
        'they count', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester, loop());
      final more = find.bySemanticsLabel(l10n.useInLoopMoreBars);
      expect(more, findsNothing);

      for (final key in ['use_in_loop_track_1', 'use_in_loop_adapt']) {
        tester.semantics.tap(
          find.semantics.byLabel(
            tester
                .widget<UseInLoopChoiceBox>(
                  find.descendant(
                    of: find.byKey(Key(key)),
                    matching: find.byType(UseInLoopChoiceBox),
                    matchRoot: true,
                  ),
                )
                .label,
          ),
        );
        await tester.pumpAndSettle();
      }

      expect(more, findsOneWidget);
      tester.semantics.tap(find.semantics.byLabel(l10n.useInLoopMoreBars));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'use_in_loop_bars'), '5');
      handle.dispose();
    });

    testWidgets('a rig with a tempo and no bars says its tempo', (
      tester,
    ) async {
      await open(tester, UseInLoopRig(bpm: 84));
      expect(find.text(l10n.useInLoopRigTempo('84', '4/4')), findsOneWidget);
    });

    testWidgets('a rig with audio and no tempo says so', (tester) async {
      await open(tester, UseInLoopRig(taken: {0}));
      expect(find.text(l10n.useInLoopRigTracksNone), findsOneWidget);
    });

    group('the foot', () {
      testWidgets('shows the load, then where the file is, then the actions', (
        tester,
      ) async {
        final rig = loop();
        await load(tester, rig);
        rig.onProgress(0.6);
        await tester.pumpAndSettle();

        expect(find.text(l10n.useInLoopLoading('BOOM')), findsOneWidget);
        expect(find.text('60%'), findsOneWidget);

        rig.import.complete(const TrackImportLanded());
        await tester.pumpAndSettle();
        expect(find.text(l10n.useInLoopLoaded('BOOM')), findsOneWidget);

        await pressKey(tester, 'library_audio_main');
        expect(
          find.byKey(const Key('library_audio_use_in_loop')),
          findsOneWidget,
        );
      });

      testWidgets('Cancel stops the load and brings the actions back', (
        tester,
      ) async {
        final rig = loop();
        await load(tester, rig);
        await pressKey(tester, 'library_audio_main');
        expect(rig.cancelled(), isTrue);

        rig.import.complete(const TrackImportCancelled());
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('library_loop_line')), findsNothing);
        expect(
          find.byKey(const Key('library_audio_use_in_loop')),
          findsOneWidget,
        );
      });

      testWidgets("never calls the file's own load another one's", (
        tester,
      ) async {
        final rig = loop();
        await open(tester, rig);
        await pressKey(tester, 'use_in_loop_track_1');
        await tester.tap(find.byKey(const Key('use_in_loop_load')));
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.byKey(const Key('library_loop_line')), findsNothing);
        }
      });

      testWidgets('on another file says what is loading', (tester) async {
        final rig = loop();
        await load(tester, rig);
        await pressKey(tester, 'library_audio_row_${rig.other.path}');

        expect(
          textOf(tester, 'library_loop_line'),
          l10n.useInLoopOtherLoading(rig.take.name, 'BOOM'),
        );
        final button = tester.widget<SetupButton>(
          find.byKey(const Key('library_audio_use_in_loop')),
        );
        expect(button.onTap, isNull);
      });

      testWidgets('lets go of a file selected again while it loaded', (
        tester,
      ) async {
        final rig = loop();
        await load(tester, rig);
        await pressKey(tester, 'library_audio_row_${rig.other.path}');
        await pressKey(tester, 'library_audio_row_${rig.take.path}');
        rig.import.complete(const TrackImportLanded());
        await tester.pumpAndSettle();
        await pressKey(tester, 'library_audio_main');

        for (final key in [
          'library_audio_use_in_loop',
          'library_audio_delete',
        ]) {
          final button = tester.widget<SetupButton>(find.byKey(Key(key)));
          expect(button.onTap, isNotNull, reason: key);
        }
      });

      testWidgets('says that the audio did not load', (tester) async {
        final rig = loop();
        await load(tester, rig);
        rig.import.complete(const TrackImportFailed(EngineResult.invalid));
        await tester.pumpAndSettle();

        expect(
          textOf(tester, 'library_loop_line'),
          l10n.useInLoopFailed('BOOM'),
        );
      });

      testWidgets('forgets how the load ended once another file is selected', (
        tester,
      ) async {
        final rig = loop();
        await load(tester, rig);
        rig.import.complete(const TrackImportFailed(EngineResult.invalid));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('library_loop_line')), findsOneWidget);

        await pressKey(tester, 'library_audio_row_${rig.other.path}');
        await pressKey(tester, 'library_audio_row_${rig.take.path}');

        expect(find.byKey(const Key('library_loop_line')), findsNothing);
      });

      testWidgets('says that the track got other audio first', (tester) async {
        final rig = loop();
        await load(tester, rig);
        rig.import.complete(
          const TrackImportRefused(TrackImportRefusal.trackNotEmpty),
        );
        await tester.pumpAndSettle();

        expect(
          textOf(tester, 'library_loop_line'),
          l10n.useInLoopTaken('BOOM'),
        );
      });
    });
  });
}
