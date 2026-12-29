import 'dart:async';
import 'dart:io';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:performance_repository/performance_repository.dart'
    hide EngineResult, TrackState;
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';
import '../../helpers/mock_backing_player.dart';
import '../../helpers/save_audio_rig.dart';

void main() {
  late AppLocalizations l10n;
  late Directory temp;
  late FakeDrive drive;

  setUpAll(() async {
    await loadScreenshotFonts();
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    temp = Directory.systemTemp.createTempSync('segno_save_audio');
    drive = FakeDrive(temp.path, storageIo: FakeStorageIo());
  });

  tearDown(() async {
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  final sheet = find.byKey(const Key('save_audio_sheet'));

  SetupOption track(WidgetTester tester, int channel) =>
      tester.widget(find.byKey(Key('save_audio_track_$channel')));

  bool canSave(WidgetTester tester) =>
      tester
          .widget<SetupButton>(find.byKey(const Key('save_audio_start')))
          .onTap !=
      null;

  testWidgets('with nothing recorded Save audio is off', (tester) async {
    await SaveAudioRig(rig: const LooperState()).pump(tester, storage: drive);
    final button = tester.widget<LibraryButton>(
      find.byKey(const Key('library_save_audio')),
    );
    expect(button.onTap, isNull);
  });

  testWidgets('saves the chosen tracks, shows the progress, and then the '
      'file selected in Saved audio', (tester) async {
    final rig = SaveAudioRig();
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');

    expect(track(tester, 0).selected, isTrue);
    expect(track(tester, 4).onTap, isNull, reason: 'it is recording');
    expect(track(tester, 7).onTap, isNull, reason: 'it is empty');
    expect(find.text(l10n.stageBarsFigure(8)), findsOneWidget);
    expect(find.text('0:16'), findsOneWidget);
    final size = tester.getSize(sheet);

    await pressKey(tester, 'save_audio_track_1');
    await pressKey(tester, 'save_audio_longer');
    await pressKey(tester, 'save_audio_tails_cut');
    await pressKey(tester, 'save_audio_mix_fx');
    expect(find.text(l10n.stageBarsFigure(9)), findsOneWidget);

    await pressKey(tester, 'save_audio_start');
    rig.progress.add(
      const RenderProgress(phase: RenderPhase.rendering, permille: 420),
    );
    await tester.pumpAndSettle();
    expect(find.text('42%'), findsOneWidget);
    expect(canSave(tester), isFalse);
    expect(tester.getSize(sheet), size, reason: 'the sheet keeps its size');
    verify(
      () => rig.looper.renderToFile(
        const SelectedRender(
          sources: {0, 2, 3},
          lengthBars: 9,
          tails: RenderTailRule.cut,
          mixFx: true,
        ),
        '/saved/Evening loop.wav',
      ),
    ).called(1);

    rig.files = [SaveAudioRig.file('Evening loop')];
    rig.outcome.complete(const RenderOutcome(result: EngineResult.ok));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text(l10n.librarySavedAudioKept), findsOneWidget);
    expect(
      find.byKey(const Key('library_audio_row_/saved/Evening loop.wav')),
      findsOneWidget,
    );
  });

  testWidgets('Cancel stops the save and keeps the sheet; again closes '
      'it', (tester) async {
    final rig = SaveAudioRig();
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_start');
    await pressKey(tester, 'save_audio_cancel');

    verify(rig.job.cancel).called(1);
    expect(sheet, findsOneWidget);
    expect(canSave(tester), isTrue);
    await pressKey(tester, 'save_audio_cancel');
    expect(sheet, findsNothing);
  });

  testWidgets('a save that ends as the sheet is dismissed leaves the Library '
      'open and no file', (tester) async {
    final rig = SaveAudioRig();
    when(rig.job.cancel).thenReturn(null);
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_start');

    await tester.tapAt(const Offset(200, 900));
    await tester.pump(const Duration(milliseconds: 20));
    rig.outcome.complete(const RenderOutcome(result: EngineResult.ok));
    await tester.pumpAndSettle();

    verify(rig.job.cancel).called(greaterThan(0));
    verify(() => rig.performance.deleteSavedAudio('/saved/Evening loop.wav'))
        .called(1);
    expect(sheet, findsNothing);
    expect(find.byKey(const Key('library_page')), findsOneWidget);
  });

  testWidgets('leaving the Library cancels the save', (tester) async {
    final rig = SaveAudioRig();
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');
    await pressKey(tester, 'save_audio_start');

    Navigator.of(tester.element(sheet)).popUntil((route) => route.isFirst);
    await tester.pumpAndSettle();

    verify(rig.job.cancel).called(greaterThan(0));
  });

  testWidgets('names what the file leaves out', (tester) async {
    final rig =
        SaveAudioRig(rig: SaveAudioRig.recordedRig(speed: SpeedFactor.half))
          ..measure = (_) => (
            result: EngineResult.ok,
            plan: const SelectedRenderPlan(
              frames: 96000,
              seconds: 2,
              commonCycle: true,
              pluginTracks: {0, 3},
              fadedTracks: {1},
            ),
          );
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');

    expect(
      find.text(
        [
          l10n.librarySaveAudioFaded('Bass'),
          l10n.librarySaveAudioPlugins('Beat, Pads'),
          l10n.librarySaveAudioSpeed,
        ].join('\n'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('tracks with no common cycle need a length', (tester) async {
    final rig = SaveAudioRig();
    final measure = rig.measure;
    rig.measure = (render) =>
        render.lengthBars == null && render.sources.length > 1
        ? (result: EngineResult.noCommonCycle, plan: null)
        : measure(render);
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');
    expect(find.text(l10n.librarySaveAudioNoCycle), findsOneWidget);
    expect(canSave(tester), isFalse);

    await pressKey(tester, 'save_audio_longer');
    expect(find.text(l10n.librarySaveAudioNoCycle), findsNothing);
    expect(canSave(tester), isTrue);
  });

  testWidgets('a name in use is refused in the keyboard, and Save uses the '
      'new one', (tester) async {
    final rig = SaveAudioRig()
      ..files = [SaveAudioRig.file('Evening loop'), SaveAudioRig.file('a')];
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_save_audio');
    expect(find.text('Evening loop 2'), findsOneWidget);

    await pressKey(tester, 'save_audio_name');
    expect(find.byKey(const Key('console_rename_sheet')), findsOneWidget);
    for (var i = 0; i < 'Evening loop 2'.length; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(l10n.librarySaveAudioNameTaken), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('ab'), findsOneWidget);

    await pressKey(tester, 'save_audio_start');
    verify(
      () =>
          rig.performance.prepareSavedAudio('ab', frames: any(named: 'frames')),
    ).called(1);
  });

  testWidgets('a saved file is copied to USB as one file, and deleted after '
      'asking', (tester) async {
    final source = File('${temp.path}/source.wav')..writeAsBytesSync([1, 2]);
    final file = SavedAudio(
      path: source.path,
      name: 'Evening loop',
      frames: 96000,
      sampleRate: 48000,
      savedAt: DateTime(2026, 12, 21),
    );
    final rig = SaveAudioRig()..files = [file];
    await rig.pump(tester, storage: drive);
    await pressKey(tester, 'library_audio_folder_saved');
    await pressKey(tester, 'library_audio_row_${file.path}');
    await pressKey(tester, 'library_audio_main');
    expect(
      File('${drive.mount}/Segno/Saved audio/Evening loop.wav')
          .readAsBytesSync(),
      [1, 2],
    );
    verifyNever(() => rig.looper.renderToFile(any(), any()));
    await pressKey(tester, 'library_audio_main');

    rig.files = [];
    await pressKey(tester, 'library_audio_delete');
    expect(find.text(l10n.librarySavedAudioDeleteBody), findsOneWidget);
    await tester.tap(find.text(l10n.libraryAudioDelete));
    await tester.pumpAndSettle();
    verify(() => rig.performance.deleteSavedAudio(file.path)).called(1);
    expect(find.text(l10n.libraryAudioEmpty), findsOneWidget);
  });

  group('Use as backing on saved audio', () {
    const playing = BackingState(
      loaded: BackingItem(digest: 'x', name: 'Click.wav'),
      player: BackingPlayerState(transport: BackingTransport.playing),
    );

    Future<SaveAudioRig> open(
      WidgetTester tester, {
      BackingPlayer? player,
      Locale? locale,
      int seconds = 16,
    }) async {
      final rig = SaveAudioRig()
        ..files = [SaveAudioRig.file('Evening loop', seconds: seconds)];
      await rig.pump(tester, storage: drive, locale: locale, backing: player);
      await pressKey(tester, 'library_audio_folder_saved');
      await pressKey(tester, 'library_audio_row_/saved/Evening loop.wav');
      return rig;
    }

    /// A player that adds the file and does not load it, for [reason].
    BackingPlayer refusing(BackingFailureReason reason) {
      final player = mockBackingPlayer();
      var state = const BackingState();
      when(() => player.state).thenAnswer((_) => state);
      when(
        () => player.useAsBacking(any(), replacing: any(named: 'replacing')),
      ).thenAnswer((_) async {
        state = BackingState(failure: BackingFailure(reason), failureCount: 1);
        return UseAsBackingOutcome.refused;
      });
      return player;
    }

    testWidgets('stands over Copy to USB, with no Rename', (tester) async {
      await open(tester);
      final button = find.byKey(const Key('library_audio_use_as_backing'));
      final copy = find.byKey(const Key('library_audio_main'));
      expect(tester.getTopLeft(button).dx, tester.getTopLeft(copy).dx);
      expect(
        tester.getBottomLeft(button).dy,
        lessThan(tester.getTopLeft(copy).dy),
      );
      expect(find.byKey(const Key('library_audio_rename')), findsNothing);
    });

    testWidgets('hands the file to the backing player, and the file can '
        'still be deleted', (tester) async {
      final player = mockBackingPlayer();
      final rig = await open(tester, player: player);
      await pressKey(tester, 'library_audio_use_as_backing');
      verify(
        () => player.importFile(
          '/saved/Evening loop.wav',
          name: 'Evening loop.wav',
        ),
      ).called(1);
      verify(() => player.useAsBacking(any())).called(1);

      rig.files = [];
      await pressKey(tester, 'library_audio_delete');
      await pressKey(tester, 'console_confirm_confirm');
      verify(() => rig.performance.deleteSavedAudio('/saved/Evening loop.wav'))
          .called(1);
    });

    testWidgets('asks before it stops a playing file', (tester) async {
      final player = mockBackingPlayer(state: playing);
      await open(tester, player: player);
      await pressKey(tester, 'library_audio_use_as_backing');
      expect(find.text(l10n.libraryBackingReplaceTitle), findsOneWidget);
      await tester.tap(find.text(l10n.cancel));
      await tester.pumpAndSettle();
      verifyNever(() => player.importFile(any(), name: any(named: 'name')));

      await pressKey(tester, 'library_audio_use_as_backing');
      await tester.tap(find.text(l10n.libraryBackingReplace));
      await tester.pumpAndSettle();
      verify(() => player.useAsBacking(any(), replacing: 'x')).called(1);
    });

    testWidgets('while it is added it cannot be deleted', (tester) async {
      await open(
        tester,
        player: mockBackingPlayer(
          import: () => Completer<BackingAsset>().future,
        ),
      );
      await pressKey(tester, 'library_audio_use_as_backing');
      expect(
        find.text(l10n.libraryBackingAdding('Evening loop')),
        findsOneWidget,
      );
      for (final key in ['use_as_backing', 'delete']) {
        expect(
          tester
              .widget<SetupButton>(find.byKey(Key('library_audio_$key')))
              .onTap,
          isNull,
          reason: key,
        );
      }
    });

    BackingPlayer failing(BackingFailureReason reason) =>
        mockBackingPlayer(import: () => Future.error(BackingFailure(reason)));
    for (final language in ['en', 'es']) {
      for (final (name, player, seconds, line) in [
        (
          'loaded',
          mockBackingPlayer,
          16,
          (AppLocalizations l) => l.libraryBackingLoaded,
        ),
        (
          'added, not loaded',
          () => mockBackingPlayer(outcome: UseAsBackingOutcome.needsConfirm),
          16,
          (AppLocalizations l) => l.libraryBackingAdded,
        ),
        (
          'added with no audio interface',
          () => refusing(BackingFailureReason.notRunning),
          16,
          (AppLocalizations l) => l.libraryBackingAddedNoDevice,
        ),
        (
          'added with no memory left',
          () => refusing(BackingFailureReason.noMemory),
          16,
          (AppLocalizations l) => l.libraryBackingAddedNoMemory,
        ),
        (
          'added and refused',
          () => refusing(BackingFailureReason.damaged),
          16,
          (AppLocalizations l) => l.libraryBackingAddedNotLoaded,
        ),
        (
          'too long',
          mockBackingPlayer,
          15 * 60 + 1,
          (AppLocalizations l) => l.libraryBackingTooLong,
        ),
        (
          'not copied',
          () => failing(BackingFailureReason.storage),
          16,
          (AppLocalizations l) => l.libraryBackingNotCopied,
        ),
        (
          'busy',
          () => failing(BackingFailureReason.busy),
          16,
          (AppLocalizations l) => l.libraryAudioExportBusy,
        ),
        (
          'damaged',
          () => failing(BackingFailureReason.damaged),
          16,
          (AppLocalizations l) => l.libraryBackingFailed,
        ),
      ]) {
        testWidgets('says how it ended: $name, $language', (tester) async {
          final locale = Locale(language);
          final words = await AppLocalizations.delegate.load(locale);
          await open(
            tester,
            player: player(),
            locale: locale,
            seconds: seconds,
          );
          expect(find.text(words.libraryUseAsBacking), findsOneWidget);
          await pressKey(tester, 'library_audio_use_as_backing');
          expect(find.text(line(words)), findsOneWidget);
        });
      }
    }
  });
}
