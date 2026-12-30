import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show LooperState, Track, TrackState;
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/updates_settings_page.dart';
import 'package:segno/settings/view/usb_update_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

class _MockUsbUpdateCubit extends MockCubit<UsbUpdateState>
    implements UsbUpdateCubit;

class _MockStorage extends Mock implements StorageRepository;

class _MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

class _MockPowerCubit extends MockCubit<PowerState> implements PowerCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockRecorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockBackingCubit extends MockCubit<BackingCubitState>
    implements BackingCubit;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

/// What the console knows about itself once `UpdateCubit.load` has run.
final _running = UpdateState(
  supported: true,
  channel: 'production',
  currentVersion: Version.parse('1.0.0'),
);

final _offer = UpdateManifest(
  version: Version.parse('1.1.0'),
  bundle: 'segno-appliance-1.1.0.raucb',
  size: 412000000,
);

void main() {
  late _MockUpdateCubit update;
  late _MockPowerCubit power;
  late GuardRegistry guards;
  late _MockStorage storage;
  late _MockUsbUpdateCubit usb;
  late _MockLooperBloc looper;
  late StreamController<UpdateState> states;
  late StreamController<LooperState> looperStates;

  setUpAll(() => registerFallbackValue(const PowerSnapshot()));

  setUp(() {
    update = _MockUpdateCubit();
    power = _MockPowerCubit();
    guards = GuardRegistry();
    storage = _MockStorage();
    usb = _MockUsbUpdateCubit();
    when(() => storage.current).thenReturn(const [
      RemovableVolume(
        generation: 1,
        fingerprint: 'fp1',
        label: 'SEGNO USB',
        fsType: 'vfat',
        sizeBytes: 1 << 30,
        status: RemovableVolumeStatus.mounted,
        mountPoint: '/media/1',
      ),
    ]);
    looper = _MockLooperBloc();
    states = StreamController<UpdateState>.broadcast();
    looperStates = StreamController<LooperState>.broadcast();
    when(update.check).thenAnswer((_) async {});
    when(update.startDownload).thenAnswer((_) async {});
    when(update.cancelDownload).thenAnswer((_) async {});
    when(update.retryInterrupted).thenAnswer((_) async {});
    when(update.discardInterrupted).thenAnswer((_) async {});
    when(update.dismissRollback).thenAnswer((_) async {});
    when(() => update.setAutoCheck(value: any(named: 'value')))
        .thenAnswer((_) async {});
    when(() => update.setExperimentalChannel(value: any(named: 'value')))
        .thenAnswer((_) async {});
    whenListen(
      power,
      const Stream<PowerState>.empty(),
      initialState: const PowerState(),
    );
  });

  tearDown(() async {
    await states.close();
    await looperStates.close();
  });

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(UpdatesSettingsPage)));

  /// Mounts the page at the pen's 1920 x 1080 with the providers the app
  /// gives it, starting in [state]; [states] drives later changes.
  Future<void> pump(
    WidgetTester tester,
    UpdateState state, {
    UsbUpdateState usbState = const UsbUpdateState(),
    LooperState looperState = const LooperState(),
    String? sessionName = 'set',
    BackingState backingState = const BackingState(),
    PerformanceRecorderState recorderState = const PerformanceRecorderIdle(),
  }) async {
    whenListen(
      usb,
      const Stream<UsbUpdateState>.empty(),
      initialState: usbState,
    );
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    whenListen(update, states.stream, initialState: state);
    whenListen(looper, looperStates.stream, initialState: looperState);
    final backing = _MockBackingCubit();
    whenListen(
      backing,
      const Stream<BackingCubitState>.empty(),
      initialState: BackingCubitState(backing: backingState),
    );
    final recorder = _MockRecorder();
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: recorderState,
    );
    final session = _MockSessionCubit();
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: SessionState(
        currentSessionName: sessionName,
        currentSessionId: sessionName,
        sessions: [
          if (sessionName != null)
            SessionSummary(id: sessionName, name: sessionName),
        ],
      ),
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<UpdateCubit>.value(value: update),
          BlocProvider<UsbUpdateCubit>.value(value: usb),
          BlocProvider<PowerCubit>.value(value: power),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          BlocProvider<SessionCubit>.value(value: session),
          BlocProvider<BackingCubit>.value(value: backing),
        ],
        child: MultiRepositoryProvider(
          providers: [
            RepositoryProvider.value(value: guards),
            RepositoryProvider<StorageRepository>.value(value: storage),
          ],
          child: MaterialApp(
            theme: AppTheme.neon,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const UpdatesSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Moves the page to [state], as the cubit would.
  Future<void> emit(WidgetTester tester, UpdateState state) async {
    when(() => update.state).thenReturn(state);
    states.add(state);
    await tester.pumpAndSettle();
  }

  /// Whether the encoder focus sits inside the widget keyed [key].
  bool focused(WidgetTester tester, String key) {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus == null) return false;
    final target = find.byKey(Key(key)).evaluate().single;
    var inside = false;
    focus.visitAncestorElements((element) {
      if (element == target) inside = true;
      return !inside;
    });
    return inside || focus == target;
  }

  Finder title(String text) => find.byWidgetPredicate(
    (widget) =>
        widget is Text &&
        widget.key == const Key('updates_status_title') &&
        widget.data == text,
  );

  group('the five panel states', () {
    testWidgets('Software updates: the installed version, Check for updates, '
        'and the encoder on the check', (tester) async {
      await pump(tester, _running);
      final l10n = l10nOf(tester);

      expect(find.text(l10n.setupSegnoVersion('1.0.0')), findsOneWidget);
      // The board's resting state has no state title, only the sentence.
      expect(find.byKey(const Key('updates_status_title')), findsNothing);
      expect(find.text(l10n.updatesPageIdle), findsOneWidget);
      expect(focused(tester, 'updates_check'), isTrue);

      await tester.tap(find.byKey(const Key('updates_check')));
      await tester.pumpAndSettle();
      verify(update.check).called(1);
      // Install from USB sits beside Check now (SetupUpdates).
      expect(find.byKey(const Key('updates_load_usb')), findsOneWidget);
    });

    testWidgets('Update available: the version and its size, one button to '
        'accept it, and nothing downloads until it is pressed', (tester) async {
      await pump(
        tester,
        _running.copyWith(phase: UpdatePhase.available, available: _offer),
      );
      final l10n = l10nOf(tester);

      expect(title(l10n.updatesPanelAvailable), findsOneWidget);
      expect(
        find.text(l10n.updatesPageVersionSize('1.1.0', 412)),
        findsOneWidget,
      );
      expect(focused(tester, 'updates_download'), isTrue);
      expect(find.text('Download and install'), findsOneWidget);
      verifyNever(update.startDownload);

      await tester.tap(find.byKey(const Key('updates_download')));
      await tester.pumpAndSettle();
      verify(update.startDownload).called(1);
    });

    testWidgets('an install RAUC is still writing for an earlier run holds '
        'the online flow and the USB load off (#1498)', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.available,
          available: _offer,
          raucInstalling: true,
        ),
      );

      // The panel says RAUC is installing, so the offer is not shown.
      expect(find.byKey(const Key('updates_download')), findsNothing);
      await tester.tap(
        find.byKey(const Key('updates_check')),
        warnIfMissed: false,
      );
      await tester.tap(
        find.byKey(const Key('updates_load_usb')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      verifyNever(update.startDownload);
      verifyNever(update.check);
      expect(find.byType(UsbUpdatePage), findsNothing);

      // Once RAUC is idle the offer is live again.
      await emit(
        tester,
        _running.copyWith(phase: UpdatePhase.available, available: _offer),
      );
      await tester.tap(find.byKey(const Key('updates_download')));
      await tester.pumpAndSettle();
      verify(update.startDownload).called(1);
    });

    testWidgets('a USB run holds the online flow off, and Install from USB '
        'still opens to it (SEG-187)', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.available,
          available: _offer,
          usbInstalling: true,
        ),
      );
      for (final key in ['updates_download', 'updates_check']) {
        await tester.tap(find.byKey(Key(key)), warnIfMissed: false);
      }
      verifyNever(update.startDownload);
      verifyNever(update.check);
      final load = find.byKey(const Key('updates_load_usb'));
      expect(load.hitTestable(), findsOneWidget);
      expect(tester.widget<SetupButton>(load).onTap, isNotNull);
    });

    group('a USB run (SEG-253)', () {
      final package = UsbUpdatePackage(
        generation: 1,
        path: '/media/1/segno-1.1.0.raucb',
        sizeBytes: 1024,
        version: Version.parse('1.1.0'),
      );
      final online = _running.copyWith(
        phase: UpdatePhase.available,
        available: _offer,
        usbInstalling: true,
      );

      for (final (phase, name, says) in [
        (
          UsbUpdatePhase.copying,
          'copying',
          (AppLocalizations l) => (l.updatesUsbCopying, null),
        ),
        (
          UsbUpdatePhase.waiting,
          'waiting for a recording',
          (AppLocalizations l) => (l.updatesPanelPaused, l.updatesUsbWaiting),
        ),
        (
          UsbUpdatePhase.installing,
          'installing',
          (AppLocalizations l) =>
              (l.updatesPanelPreparing, l.updatesPagePreparing),
        ),
      ]) {
        testWidgets('$name shows in place of the online offer, and the focus '
            'is on Install from USB', (tester) async {
          await pump(
            tester,
            online,
            usbState: UsbUpdateState(
              phase: phase,
              chosen: package,
              progress: 0.4,
            ),
          );
          final l10n = l10nOf(tester);
          final (heading, sentence) = says(l10n);
          expect(title(heading), findsOneWidget);
          expect(find.text(l10n.updatesPageVersion('1.1.0')), findsOneWidget);
          expect(
            find.byKey(const Key('updates_status_sentence')),
            sentence == null ? findsNothing : findsOneWidget,
          );
          if (sentence != null) expect(find.text(sentence), findsOneWidget);
          expect(
            find.text(l10n.updatesPagePercent(40)),
            phase == UsbUpdatePhase.installing ? findsOneWidget : findsNothing,
          );
          expect(find.byKey(const Key('updates_download')), findsNothing);
          expect(focused(tester, 'updates_load_usb'), isTrue);
        });
      }

      testWidgets('that failed says why over the online state, and Dismiss '
          'puts it away', (tester) async {
        await pump(
          tester,
          online.copyWith(usbInstalling: false),
          usbState: UsbUpdateState(
            phase: UsbUpdatePhase.failed,
            chosen: package,
            error: UsbUpdateError.removed,
          ),
        );
        final l10n = l10nOf(tester);
        expect(find.text(l10n.updatesUsbRemoved), findsOneWidget);
        expect(find.byKey(const Key('updates_download')), findsOneWidget);
        await tester.tap(find.byKey(const Key('updates_usb_failed_dismiss')));
        verify(() => usb.back()).called(1);
      });
    });

    testWidgets('Ready to install says the drive can come out only for a USB '
        'package, once nothing uses the drive (SEG-187)', (tester) async {
      final staged = _running.copyWith(
        phase: UpdatePhase.staged,
        available: _offer,
      );
      await pump(tester, staged);
      expect(find.textContaining('You can remove the drive.'), findsNothing);
      final backup = guards.enter(
        GuardKind.transfer,
        const GuardScope.removable(1),
        purpose: 'backup',
      );
      await emit(tester, staged.copyWith(stagedDrive: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      // A backup is still writing to it.
      expect(find.textContaining('You can remove the drive.'), findsNothing);
      backup.release();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.textContaining('You can remove the drive.'), findsOneWidget);
    });

    testWidgets('Installing: after an app restart mid-install the panel says '
        'RAUC is still installing, with no Cancel, until it lands in Ready to '
        'install (#1507)', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.interrupted,
          interrupted: Version.parse('1.1.0'),
          raucInstalling: true,
        ),
      );
      final l10n = l10nOf(tester);

      expect(title(l10n.updatesPanelPreparing), findsOneWidget);
      expect(title(l10n.updatesPanelPaused), findsNothing);
      expect(find.text(l10n.updatesPageVersion('1.1.0')), findsOneWidget);
      expect(find.text(l10n.updatesPageRaucInstalling), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('updates_status_sentence')))
            .style!
            .color,
        SetupPalette.standard.muted,
      );
      expect(find.byKey(const Key('updates_retry')), findsNothing);
      expect(find.byKey(const Key('updates_discard')), findsNothing);
      expect(find.byKey(const Key('updates_cancel')), findsNothing);
      // The panel's own state, not a dimmed one.
      expect(
        tester
            .widget<Opacity>(
              find
                  .ancestor(
                    of: find.byKey(const Key('updates_check')),
                    matching: find.byType(Opacity),
                  )
                  .last,
            )
            .opacity,
        1,
      );
      expect(
        tester
            .widget<SetupOption>(
              find.byKey(const Key('updates_channel_experimental')),
            )
            .onTap,
        isNull,
      );

      // RAUC finished; the helper staged what it wrote.
      await emit(
        tester,
        _running.copyWith(
          phase: UpdatePhase.staged,
          available: UpdateManifest(version: _offer.version, bundle: ''),
        ),
      );
      expect(title(l10n.updatesPanelReady), findsOneWidget);
      expect(focused(tester, 'updates_install_restart'), isTrue);
    });

    testWidgets('Installing: an install RAUC did not finish comes back as '
        'Update paused, with Retry focused (#1507)', (tester) async {
      final paused = _running.copyWith(
        phase: UpdatePhase.interrupted,
        interrupted: Version.parse('1.1.0'),
      );
      await pump(tester, paused.copyWith(raucInstalling: true));
      final l10n = l10nOf(tester);

      await emit(tester, paused);
      expect(title(l10n.updatesPanelPaused), findsOneWidget);
      expect(focused(tester, 'updates_retry'), isTrue);
    });

    testWidgets('a manifest without a size shows the version alone', (
      tester,
    ) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.available,
          available: UpdateManifest(version: _offer.version, bundle: 'b'),
        ),
      );
      final l10n = l10nOf(tester);

      expect(find.text(l10n.updatesPageVersion('1.1.0')), findsOneWidget);
    });

    testWidgets('Downloading: a real bar and Cancel, with the check and the '
        'channel locked', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.downloading,
          available: _offer,
          progress: 0.32,
        ),
      );
      final l10n = l10nOf(tester);

      expect(title(l10n.updatesPanelDownloading), findsOneWidget);
      final bar = tester.widget<FractionallySizedBox>(
        find.descendant(
          of: find.byKey(const Key('updates_progress')),
          matching: find.byType(FractionallySizedBox),
        ),
      );
      expect(bar.widthFactor, closeTo(0.32, 0.001));
      expect(find.text(l10n.updatesPagePercent(32)), findsOneWidget);
      expect(focused(tester, 'updates_cancel'), isTrue);
      expect(
        tester
            .widget<SetupOption>(
              find.byKey(const Key('updates_channel_experimental')),
            )
            .onTap,
        isNull,
      );

      await tester.tap(find.byKey(const Key('updates_check')));
      await tester.tap(find.byKey(const Key('updates_cancel')));
      await tester.pumpAndSettle();
      verifyNever(update.check);
      verify(update.cancelDownload).called(1);
    });

    testWidgets('Preparing: from 40% the panel says so, that it cannot be '
        'cancelled, and to keep the console on (SEG-180)', (tester) async {
      final downloading = _running.copyWith(
        phase: UpdatePhase.downloading,
        available: _offer,
        progress: 0.39,
      );
      await pump(tester, downloading);
      expect(title('Downloading'), findsOneWidget);
      expect(find.byKey(const Key('updates_status_sentence')), findsNothing);
      expect(find.byKey(const Key('updates_cancel')), findsOneWidget);

      await emit(tester, downloading.copyWith(progress: 0.41));
      expect(title('Preparing the update'), findsOneWidget);
      expect(
        find.text(
          'This part cannot be cancelled. Keep the console switched on.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('updates_progress')), findsOneWidget);
      expect(find.byKey(const Key('updates_cancel')), findsNothing);
    });

    testWidgets('Ready to install: Install and restart goes through the power '
        "flow's restart, never a reboot of its own", (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.staged,
          available: UpdateManifest(version: _offer.version, bundle: ''),
        ),
      );
      final l10n = l10nOf(tester);

      expect(title(l10n.updatesPanelReady), findsOneWidget);
      expect(find.text(l10n.updatesPageVersion('1.1.0')), findsOneWidget);
      expect(find.text(l10n.updatesRestartBusySubtitle), findsOneWidget);
      expect(focused(tester, 'updates_install_restart'), isTrue);

      await tester.tap(find.byKey(const Key('updates_install_restart')));
      await tester.pumpAndSettle();
      verify(
        () => power.restart(
          const PowerSnapshot(
            currentSessionName: 'set',
            sessionHasContent: false,
          ),
          save: any(named: 'save'),
        ),
      ).called(1);
    });

    testWidgets('Update paused: the interrupted sentence, Retry and Cancel, '
        'and the encoder on Retry', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.interrupted,
          interrupted: Version.parse('1.1.0'),
        ),
      );
      final l10n = l10nOf(tester);

      expect(title(l10n.updatesPanelPaused), findsOneWidget);
      expect(
        find.text('Download interrupted. The current software is unchanged.'),
        findsOneWidget,
      );
      expect(find.text(l10n.updatesPageVersion('1.1.0')), findsOneWidget);
      expect(focused(tester, 'updates_retry'), isTrue);

      await tester.tap(find.byKey(const Key('updates_retry')));
      await tester.pumpAndSettle();
      verify(update.retryInterrupted).called(1);

      await tester.tap(find.byKey(const Key('updates_discard')));
      await tester.pumpAndSettle();
      verify(update.discardInterrupted).called(1);
    });
  });

  group('failures', () {
    testWidgets('a failed download names the download and retries it — not '
        'the check', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.error,
          failure: UpdateFailure.download,
          available: _offer,
          errorMessage: 'connection reset',
        ),
      );
      final l10n = l10nOf(tester);

      expect(find.text(l10n.updatesPageDownloadFailed), findsOneWidget);
      expect(focused(tester, 'updates_retry'), isTrue);

      await tester.tap(find.byKey(const Key('updates_retry')));
      await tester.pumpAndSettle();
      verify(update.startDownload).called(1);
      verifyNever(update.check);
    });

    testWidgets('a read-only boot partition says so, and its action is the '
        "power flow's restart, not a retry", (tester) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.error,
          failure: UpdateFailure.bootReadOnly,
          available: _offer,
        ),
      );
      final l10n = l10nOf(tester);

      expect(find.text(l10n.updatesPageBootReadOnly), findsOneWidget);
      expect(find.text(l10n.updatesPageDownloadFailed), findsNothing);
      expect(find.byKey(const Key('updates_retry')), findsNothing);
      expect(focused(tester, 'updates_restart'), isTrue);

      await tester.tap(find.byKey(const Key('updates_restart')));
      await tester.pumpAndSettle();
      verify(
        () => power.restart(
          const PowerSnapshot(
            currentSessionName: 'set',
            sessionHasContent: false,
          ),
          save: any(named: 'save'),
        ),
      ).called(1);
    });

    testWidgets('a failed check says so, and its retry is the check', (
      tester,
    ) async {
      await pump(
        tester,
        _running.copyWith(
          phase: UpdatePhase.error,
          failure: UpdateFailure.check,
        ),
      );
      final l10n = l10nOf(tester);

      expect(find.text(l10n.updatesPageCheckFailed), findsOneWidget);
      expect(find.byKey(const Key('updates_retry')), findsNothing);
      expect(focused(tester, 'updates_check'), isTrue);
    });

    testWidgets('a rolled-back update stays noticed, naming both versions, '
        'until it is dismissed', (tester) async {
      await pump(
        tester,
        _running.copyWith(
          rollback: (
            attempted: Version.parse('1.1.0'),
            restored: Version.parse('1.0.0'),
          ),
        ),
      );

      expect(
        find.text(
          'Segno 1.1.0 did not start, so the console went back to 1.0.0.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('updates_rollback_dismiss')));
      await tester.pumpAndSettle();
      verify(update.dismissRollback).called(1);
    });

    testWidgets('no notice without a rollback', (tester) async {
      await pump(tester, _running);
      expect(find.byKey(const Key('updates_rollback_notice')), findsNothing);
    });
  });

  group('the encoder', () {
    testWidgets("lands on each state's action as the state arrives", (
      tester,
    ) async {
      await pump(tester, _running);
      expect(focused(tester, 'updates_check'), isTrue);

      await emit(
        tester,
        _running.copyWith(phase: UpdatePhase.available, available: _offer),
      );
      expect(focused(tester, 'updates_download'), isTrue);

      await emit(
        tester,
        _running.copyWith(phase: UpdatePhase.downloading, available: _offer),
      );
      expect(focused(tester, 'updates_cancel'), isTrue);

      await emit(
        tester,
        _running.copyWith(phase: UpdatePhase.staged, available: _offer),
      );
      expect(focused(tester, 'updates_install_restart'), isTrue);
    });

    testWidgets('a press on the focused action runs it', (tester) async {
      await pump(
        tester,
        _running.copyWith(phase: UpdatePhase.available, available: _offer),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      verify(update.startDownload).called(1);
    });
  });

  group('a finished download restarts by itself (SEG-271)', () {
    final downloading = _running.copyWith(
      phase: UpdatePhase.downloading,
      available: _offer,
      progress: 0.99,
    );
    final staged = _running.copyWith(
      phase: UpdatePhase.staged,
      available: _offer,
    );
    const playing = LooperState(
      tracks: [Track(state: TrackState.playing, lengthFrames: 1)],
    );

    /// Ends the download, without waiting for the countdown to run out.
    Future<void> finish(WidgetTester tester) async {
      when(() => update.state).thenReturn(staged);
      states.add(staged);
      await tester.pump();
      await tester.pump();
    }

    void verifyRestarts(int times) =>
        verify(() => power.restart(any(), save: any(named: 'save')))
            .called(times);

    void verifyNoRestart() =>
        verifyNever(() => power.restart(any(), save: any(named: 'save')));

    testWidgets('after ten seconds, counted down', (tester) async {
      await pump(tester, downloading);
      final l10n = l10nOf(tester);
      await finish(tester);
      expect(find.text(l10n.updatesRestartCountdown(10)), findsOneWidget);
      expect(find.text(l10n.updatesRestartBusySubtitle), findsOneWidget);
      expect(focused(tester, 'updates_install_restart'), isTrue);

      await tester.pump(const Duration(milliseconds: 4500));
      expect(find.text(l10n.updatesRestartCountdown(6)), findsOneWidget);
      verifyNoRestart();

      await tester.pump(const Duration(milliseconds: 5600));
      await tester.pumpAndSettle();
      verifyRestarts(1);
      // Refused or failed, it waits for a press.
      expect(title(l10n.updatesPanelReady), findsOneWidget);
      expect(find.byKey(const Key('updates_cancel_restart')), findsNothing);
    });

    testWidgets('unless Cancel is pressed', (tester) async {
      await pump(tester, downloading);
      final l10n = l10nOf(tester);
      await finish(tester);
      await tester.tap(find.byKey(const Key('updates_cancel_restart')));
      await tester.pumpAndSettle();
      expect(title(l10n.updatesPanelReady), findsOneWidget);
      expect(find.byKey(const Key('updates_restart_bar')), findsNothing);
      await tester.pump(const Duration(seconds: 20));
      verifyNoRestart();
    });

    testWidgets('once when Install and restart is pressed first', (
      tester,
    ) async {
      await pump(tester, downloading);
      await finish(tester);
      await tester.tap(find.byKey(const Key('updates_install_restart')));
      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
      verifyRestarts(1);
    });

    testWidgets('not while a loop plays', (tester) async {
      await pump(tester, downloading, looperState: playing);
      await finish(tester);
      expect(title(l10nOf(tester).updatesPanelReady), findsOneWidget);
      expect(find.byKey(const Key('updates_restart_bar')), findsNothing);
    });

    testWidgets('not while the backing plays', (tester) async {
      await pump(
        tester,
        downloading,
        backingState: const BackingState(
          player: BackingPlayerState(transport: BackingTransport.playing),
        ),
      );
      await finish(tester);
      expect(title(l10nOf(tester).updatesPanelReady), findsOneWidget);
      expect(find.byKey(const Key('updates_restart_bar')), findsNothing);
    });

    testWidgets('not over a performance being recorded, which it would have '
        'to ask about', (tester) async {
      await pump(
        tester,
        downloading,
        recorderState: const PerformanceRecorderArmed(
          elapsed: Duration.zero,
          overrun: false,
        ),
      );
      await finish(tester);
      expect(title(l10nOf(tester).updatesPanelReady), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
      verifyNoRestart();
    });

    testWidgets('and stops when a loop starts', (tester) async {
      await pump(tester, downloading);
      await finish(tester);
      expect(find.byKey(const Key('updates_restart_bar')), findsOneWidget);
      when(() => looper.state).thenReturn(playing);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('updates_restart_bar')), findsNothing);
      verifyNoRestart();
    });

    testWidgets('not over an unnamed session, which it would have to ask '
        'about', (tester) async {
      await pump(
        tester,
        downloading,
        sessionName: null,
        looperState: const LooperState(
          tracks: [Track(state: TrackState.stopped, lengthFrames: 1)],
        ),
      );
      await finish(tester);
      expect(title(l10nOf(tester).updatesPanelReady), findsOneWidget);
      expect(find.byKey(const Key('updates_restart_bar')), findsNothing);
    });

    testWidgets('not when another page opens over it', (tester) async {
      await pump(tester, downloading);
      await finish(tester);
      NavigatorState navigator() => tester.state(find.byType(Navigator));
      navigator().push(
        MaterialPageRoute<void>(builder: (_) => const SizedBox()),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));
      navigator().pop();
      await tester.pumpAndSettle();
      expect(title(l10nOf(tester).updatesPanelReady), findsOneWidget);
      verifyNoRestart();
    });

    testWidgets('not for an update that was ready before', (tester) async {
      await pump(tester, _running.copyWith(phase: UpdatePhase.checking));
      await finish(tester);
      expect(title(l10nOf(tester).updatesPanelReady), findsOneWidget);
      expect(find.byKey(const Key('updates_restart_bar')), findsNothing);
    });

    testWidgets('and waits as long with animations off', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pump(tester, downloading);
      await finish(tester);
      await tester.pump(const Duration(seconds: 9));
      verifyNoRestart();
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.pumpAndSettle();
      verifyRestarts(1);
    });
  });

  group('layout', () {
    testWidgets('This version fills the left half; its buttons sit centred '
        'under the version (SetupUpdates)', (tester) async {
      await pump(tester, _running);
      final status = tester.getRect(find.byKey(const Key('updates_status')));
      expect(status.left, 24);
      expect(status.top, 112 + 14);
      expect(status.bottom, 1080 - 18);
      expect(status.width, (1920 - 48 - 12) / 2);
      final installed = tester.getRect(
        find.byKey(const Key('updates_installed')),
      );
      final check = tester.getRect(find.byKey(const Key('updates_check')));
      final usb = tester.getRect(find.byKey(const Key('updates_load_usb')));
      expect(installed.center.dx, closeTo(status.center.dx, 0.5));
      expect(check.top, greaterThan(installed.bottom));
      expect(usb.top, check.top);
      expect(usb.left - check.right, 12);
      expect((check.left + usb.right) / 2, closeTo(status.center.dx, 0.5));
    });
  });

  group('settings and links', () {
    testWidgets('Check for updates is a pick of Automatically and Only when '
        'I ask', (tester) async {
      await pump(tester, _running);

      await tester.tap(find.byKey(const Key('updates_auto_check_off')));
      await tester.pumpAndSettle();
      verify(() => update.setAutoCheck(value: false)).called(1);
    });

    testWidgets('the channel is a pick of Stable and Experimental', (
      tester,
    ) async {
      await pump(tester, _running);
      final l10n = l10nOf(tester);

      expect(find.text(l10n.setupStable), findsOneWidget);
      expect(find.text(l10n.setupUpdateChannelHelp), findsOneWidget);
      await tester.tap(find.byKey(const Key('updates_channel_experimental')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('updates_experimental_ask')), findsOneWidget);
      expect(find.text('Switch to Experimental?'), findsOneWidget);
      expect(
        find.text(
          'Experimental builds may be unstable. Updates come from this '
          'channel until you switch back.',
        ),
        findsOneWidget,
      );
      verifyNever(
        () => update.setExperimentalChannel(value: any(named: 'value')),
      );

      await tester.tap(find.byKey(const Key('console_confirm_confirm')));
      await tester.pumpAndSettle();
      verify(() => update.setExperimentalChannel(value: true)).called(1);
    });

    testWidgets('Cancel stays on Stable', (tester) async {
      await pump(tester, _running);
      await tester.tap(find.byKey(const Key('updates_channel_experimental')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('console_confirm_cancel')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('updates_experimental_ask')), findsNothing);
      verifyNever(
        () => update.setExperimentalChannel(value: any(named: 'value')),
      );
    });

    testWidgets('a check that ends under the question leaves the encoder '
        'on it', (tester) async {
      await pump(tester, _running.copyWith(phase: UpdatePhase.checking));
      await tester.tap(find.byKey(const Key('updates_channel_experimental')));
      await tester.pumpAndSettle();
      expect(focused(tester, 'console_confirm_cancel'), isTrue);

      await emit(
        tester,
        _running.copyWith(phase: UpdatePhase.available, available: _offer),
      );
      expect(focused(tester, 'console_confirm_cancel'), isTrue);
    });

    testWidgets('going back to Stable does not ask', (tester) async {
      await pump(tester, _running.copyWith(channel: 'experimental'));
      await tester.tap(find.byKey(const Key('updates_channel_production')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('updates_experimental_ask')), findsNothing);
      verify(() => update.setExperimentalChannel(value: false)).called(1);
    });

    testWidgets('About and Controller firmware are rows on the page', (
      tester,
    ) async {
      await pump(tester, _running);
      expect(find.byKey(const Key('updates_about_row')), findsOneWidget);
      expect(find.byKey(const Key('updates_controller_row')), findsOneWidget);
    });

    testWidgets('an unsupported platform offers no check and no automatic '
        'settings, and still leads to About', (tester) async {
      await pump(tester, const UpdateState());
      final l10n = l10nOf(tester);

      expect(find.text(l10n.updatesUnsupportedBanner), findsOneWidget);
      expect(find.byKey(const Key('updates_check')), findsNothing);
      expect(find.byKey(const Key('updates_automatic')), findsNothing);
      expect(find.byKey(const Key('updates_about_row')), findsOneWidget);
    });
  });
}
