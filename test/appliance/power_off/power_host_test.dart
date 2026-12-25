import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/cubit/power_inputs_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/appliance/power_off/power_host.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:update_repository/update_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';
import 'fake_power_key_source.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockRecorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

class _MockBackingCubit extends MockCubit<BackingCubitState>
    implements BackingCubit;

class _MockUpdateRepository extends Mock implements UpdateRepository;

class _MockSettingsRepository extends Mock implements SettingsRepository;

const _loops = LooperState(
  tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
);

void main() {
  // The panel is laid out for the app's own face, not the test font's wide
  // squares.
  setUpAll(loadScreenshotFonts);

  group(PowerHost, () {
    late FakePowerKeySource keys;
    late PowerCubit cubit;
    var stopFails = false;
    var resetFails = false;
    var installerBusy = false;
    late _MockLooperBloc looper;
    late _MockSessionCubit session;
    late _MockRecorder recorder;
    late _MockPedalRepository pedal;
    late _MockPerformance performance;
    late StreamController<PedalEvent> pedalEvents;
    late List<String> log;
    late PowerStorage storage;

    setUpAll(() {
      registerFallbackValue(const LooperCutSoundPressed());
      registerFallbackValue(Duration.zero);
    });

    setUp(() {
      log = <String>[];
      keys = FakePowerKeySource();
      storage = PowerStorage();
      stopFails = false;
      resetFails = false;
      installerBusy = false;
      cubit = PowerCubit(
        log: silentLog,
        stopTransport: () {
          log.add('stop');
          if (stopFails) throw StateError('transport stuck');
        },
        flush: ({required retry}) => log.add('flush'),
        storage: storage,
        guards: GuardRegistry(),
        pedalGoodbye: () => log.add('pedal'),
        pedalResume: () => log.add('pedal back'),
        powerOff: () async {
          log.add('powerOff');
          if (resetFails) throw StateError('helper');
        },
        reboot: () async => log.add('reboot'),
        updateInstalling: () async => installerBusy,
        markHold: Duration.zero,
      );
      looper = _MockLooperBloc();
      session = _MockSessionCubit();
      recorder = _MockRecorder();
      pedal = _MockPedalRepository();
      performance = _MockPerformance();
      when(() => performance.lastTake).thenReturn('/take');
      pedalEvents = StreamController<PedalEvent>.broadcast();
      whenListen(
        looper,
        const Stream<LooperState>.empty(),
        initialState: _loops,
      );
      when(() => looper.add(any())).thenReturn(null);
      whenListen(
        recorder,
        const Stream<PerformanceRecorderState>.empty(),
        initialState: const PerformanceRecorderIdle(),
      );
      whenListen(
        session,
        const Stream<SessionState>.empty(),
        initialState: const SessionState(),
      );
      when(() => session.saveKeepingAudio()).thenAnswer((_) async {});
      when(() => session.refreshSessions()).thenAnswer((_) async {});
      when(() => pedal.events).thenAnswer((_) => pedalEvents.stream);
    });

    tearDown(() async {
      await cubit.close();
      await keys.close();
      await pedalEvents.close();
    });

    Future<void> pumpHost(
      WidgetTester tester, {
      UpdateCubit? update,
      BackingCubit? backing,
      bool lowInternalSpace = false,
    }) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpApp(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<PedalRepository>.value(value: pedal),
            RepositoryProvider<PerformanceRepository>.value(value: performance),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<PowerCubit>.value(value: cubit),
              BlocProvider(
                create: (_) => testStorageCubit(low: lowInternalSpace),
              ),
              BlocProvider(
                create: (_) => PowerInputsCubit(
                  pedal: pedal,
                  console: testConsoleServices(powerKey: keys),
                ),
              ),
              if (update != null)
                BlocProvider<UpdateCubit>.value(value: update),
              if (backing != null)
                BlocProvider<BackingCubit>.value(value: backing),
              BlocProvider<LooperBloc>.value(value: looper),
              BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
              BlocProvider<SessionCubit>.value(value: session),
            ],
            child: const PowerHost(
              child: Scaffold(body: SizedBox(key: Key('power_host_child'))),
            ),
          ),
        ),
      );
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      // Past the open or the close, and past the moment that Power options
      // ignore their commits.
      await tester.pump(PowerCubit.turnedHold);
    }

    /// Pumps the panel's close frame by frame. Every frame shows [shown] and
    /// Power options' buttons only with [options], until the panel is gone.
    Future<void> expectClosesShowing(
      WidgetTester tester,
      Finder shown, {
      bool options = false,
    }) async {
      await tester.pump();
      var frames = 0;
      final buttons = options ? findsOneWidget : findsNothing;
      while (find.byKey(const Key('power_dialog')).evaluate().isNotEmpty) {
        expect(shown, findsOneWidget);
        expect(find.byKey(const Key('power_cancel')), buttons);
        expect(find.byKey(const Key('power_restart')), buttons);
        expect(find.byKey(const Key('power_shut_down')), buttons);
        await tester.pump(const Duration(milliseconds: 16));
        expect(++frames, lessThan(100), reason: 'the panel never closed');
      }
      expect(frames, greaterThan(0), reason: 'the close was not seen');
    }

    Future<void> openOptions(
      WidgetTester tester, {
      UpdateCubit? update,
      BackingCubit? backing,
    }) async {
      await pumpHost(tester, update: update, backing: backing);
      await tester.pump();
      keys.emitPress();
      await settle(tester);
    }

    void named() => whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: const SessionState(
        currentSessionId: 'set',
        currentSessionName: 'set',
      ),
    );

    Future<void> pushUnderlay(WidgetTester tester) async {
      Navigator.of(
        tester.element(find.byKey(const Key('power_host_child'))),
        rootNavigator: true,
      ).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const Scaffold(body: SizedBox(key: Key('power_underlay'))),
        ),
      );
      await settle(tester);
    }

    testWidgets('every press opens Power options, loops or not', (
      tester,
    ) async {
      whenListen(
        looper,
        const Stream<LooperState>.empty(),
        initialState: const LooperState(),
      );
      await openOptions(tester);

      expect(find.byKey(const Key('power_dialog')), findsOneWidget);
      expect(find.text('Power'), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsOneWidget);
      expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
      expect(cubit.state.phase, PowerPhase.options);
    });

    testWidgets('press while a copy holds a drive refuses with the transfer '
        'words, and halts nothing', (tester) async {
      // No Storage page has read since the lease was taken: the power flow
      // must ask at the press, not trust a page's last state.
      storage.transfer = true;

      await pumpHost(tester);
      await tester.pump();
      keys.emitPress();
      await settle(tester);

      expect(cubit.state.phase, PowerPhase.refuse);
      expect(find.text('Wait for the transfer'), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsNothing);
      expect(find.byKey(const Key('power_shut_down')), findsNothing);
      expect(log, isEmpty);

      // Once the copy is done, the same press opens Power options.
      await tester.tap(find.byKey(const Key('power_keep_playing')));
      await settle(tester);
      storage.transfer = false;
      keys.emitPress();
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.options);
    });

    group('an update in flight', () {
      final offer = UpdateManifest(
        version: Version.parse('1.1.0'),
        bundle: 'segno-appliance-1.1.0.raucb',
      );
      late StreamController<double> download;
      late StreamController<UsbInstallReport> usbReports;
      late UpdateCubit update;
      late bool raucInstalling;

      setUp(() async {
        download = StreamController<double>();
        final updates = _MockUpdateRepository();
        raucInstalling = false;
        usbReports = StreamController<UsbInstallReport>.broadcast(sync: true);
        addTearDown(usbReports.close);
        when(() => updates.usbInstallReports)
            .thenAnswer((_) => usbReports.stream);
        when(() => updates.isSupported).thenReturn(true);
        when(() => updates.channel).thenReturn('production');
        when(updates.currentVersion)
            .thenAnswer((_) async => Version.parse('1.0.0'));
        when(updates.stagedVersion).thenAnswer((_) async => Version.none);
        when(updates.checkForUpdate).thenAnswer((_) async => offer);
        when(updates.installInProgress).thenAnswer((_) async => raucInstalling);
        when(updates.interruptedInstall).thenAnswer((_) async => null);
        when(() => updates.downloadAndStage(offer))
            .thenAnswer((_) => download.stream);
        update = UpdateCubit(
          updates: updates,
          settings: _MockSettingsRepository(),
        );
        await update.check();
      });

      tearDown(() async {
        await update.close();
        // Not awaited: the done future of a controller nobody listens to
        // never completes.
        unawaited(download.close());
      });

      testWidgets('press while an online update downloads refuses with the '
          'update words; once the download fails, the same press opens '
          'Power options', (tester) async {
        await pumpHost(tester, update: update);
        await tester.pump();
        unawaited(update.startDownload());
        keys.emitPress();
        await settle(tester);

        expect(cubit.state.refusal, PowerRefusal.update);
        expect(find.text('Wait for the update'), findsOneWidget);
        expect(find.byKey(const Key('power_restart')), findsNothing);
        expect(find.byKey(const Key('power_shut_down')), findsNothing);

        await tester.tap(find.byKey(const Key('power_keep_playing')));
        await settle(tester);
        download.addError(Exception('sha mismatch'));
        await tester.pump();
        expect(update.state.phase, UpdatePhase.error);
        keys.emitPress();
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(log, isEmpty);
      });

      testWidgets('Keep playing closes the update refusal showing it, never '
          'Power options (SEG-100)', (tester) async {
        await pumpHost(tester, update: update);
        await tester.pump();
        unawaited(update.startDownload());
        keys.emitPress();
        await settle(tester);
        // The refusal opens over the frame settle ends on; let it finish.
        await settle(tester);
        expect(find.text('Wait for the update'), findsOneWidget);

        await tester.tap(find.byKey(const Key('power_keep_playing')));
        await expectClosesShowing(tester, find.text('Wait for the update'));
        expect(cubit.state.phase, PowerPhase.idle);
      });

      testWidgets('press during a download refuses; once it has staged, the '
          'same press opens Power options with the install line', (
        tester,
      ) async {
        await pumpHost(tester, update: update);
        await tester.pump();
        unawaited(update.startDownload());
        download.add(0.7);
        keys.emitPress();
        await settle(tester);
        expect(cubit.state.refusal, PowerRefusal.update);

        await tester.tap(find.byKey(const Key('power_keep_playing')));
        await settle(tester);
        unawaited(download.close());
        await tester.pump();
        expect(update.state.phase, UpdatePhase.staged);
        keys.emitPress();
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(
          find.text('Segno 1.1.0 installs during the restart.'),
          findsOneWidget,
        );
      });

      testWidgets('the open refusal follows the download, and turns into '
          'Power options with the install line once it has staged '
          '(SEG-182)', (tester) async {
        named();
        await pumpHost(tester, update: update);
        await tester.pump();
        unawaited(update.startDownload());
        keys.emitPress();
        await settle(tester);
        expect(find.text('Installing Segno 1.1.0 · 0%'), findsOneWidget);

        download.add(0.62);
        await tester.pump();
        await tester.pump();
        expect(find.text('Installing Segno 1.1.0 · 62%'), findsOneWidget);
        expect(cubit.state.refusal, PowerRefusal.update);

        unawaited(download.close());
        await tester.pump();
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(find.text('Wait for the update'), findsNothing);
        expect(find.byKey(const Key('power_dialog')), findsOneWidget);
        expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
        expect(
          find.text('Segno 1.1.0 installs during the restart.'),
          findsOneWidget,
        );
        expect(log, isEmpty);
      });

      testWidgets('a download that fails while RAUC still writes keeps the '
          'refusal, without the line, until RAUC is done', (tester) async {
        await pumpHost(tester, update: update);
        await tester.pump();
        unawaited(update.startDownload());
        keys.emitPress();
        await settle(tester);

        raucInstalling = true;
        download.addError(Exception('helper died'));
        await settle(tester);
        expect(cubit.state.refusal, PowerRefusal.update);
        expect(find.textContaining('Installing Segno'), findsNothing);

        raucInstalling = false;
        await tester.pump(const Duration(seconds: 2));
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
      });

      testWidgets('a refusal from the installer itself, for an install the '
          'app has no record of, also turns into Power options', (
        tester,
      ) async {
        named();
        await openOptions(tester, update: update);
        installerBusy = raucInstalling = true;
        await tester.tap(find.byKey(const Key('power_restart')));
        await settle(tester);
        expect(cubit.state.refusal, PowerRefusal.update);
        expect(find.text('Wait for the update'), findsOneWidget);

        installerBusy = raucInstalling = false;
        await tester.pump(const Duration(seconds: 2));
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
      });

      testWidgets('Power options that replace the refusal wait for the '
          'listing that names an unnamed session', (tester) async {
        final listed = Completer<void>();
        when(() => session.refreshSessions()).thenAnswer((_) => listed.future);
        await pumpHost(tester, update: update);
        await tester.pump();
        unawaited(update.startDownload());
        keys.emitPress();
        await settle(tester);
        unawaited(download.close());
        await tester.pump();
        await settle(tester);
        expect(cubit.state.refusal, PowerRefusal.update);

        listed.complete();
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
      });

      testWidgets('a USB install shows no progress line; its end turns the '
          'open refusal into Power options, and opens nothing when the '
          'refusal is gone', (tester) async {
        // The update cubit listens from setUp, outside the test's fake clock.
        Future<void> report(UsbInstallReport report) =>
            tester.runAsync(() async => usbReports.add(report));
        await pumpHost(tester, update: update);
        await tester.pump();
        await report(UsbInstallReport.started);
        keys.emitPress();
        await settle(tester);
        expect(find.text('Wait for the update'), findsOneWidget);
        expect(find.textContaining('Installing Segno'), findsNothing);

        await report(UsbInstallReport.ended);
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(find.byKey(const Key('power_shut_down')), findsOneWidget);

        await tester.tap(find.byKey(const Key('power_cancel')));
        await settle(tester);
        await report(UsbInstallReport.started);
        await tester.pump();
        await report(UsbInstallReport.ended);
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.idle);
        expect(find.byKey(const Key('power_dialog')), findsNothing);
      });

      testWidgets('Install and restart waits for a USB install, and reboots '
          'once it has ended', (tester) async {
        named();
        await pumpHost(tester, update: update);
        await tester.pump();
        usbReports.add(UsbInstallReport.started);
        final context = tester.element(
          find.byKey(const Key('power_host_child')),
        );
        requestRestart(context);
        await settle(tester);

        expect(cubit.state.refusal, PowerRefusal.update);
        expect(find.text('Wait for the update'), findsOneWidget);
        expect(log, isEmpty);
        verifyNever(() => session.saveKeepingAudio());

        await tester.tap(find.byKey(const Key('power_keep_playing')));
        await settle(tester);
        usbReports.add(UsbInstallReport.ended);
        requestRestart(context);
        await settle(tester);
        expect(log, ['stop', 'flush', 'pedal', 'reboot']);
        verify(() => session.saveKeepingAudio()).called(1);
      });
    });

    testWidgets('a staged update adds its line', (tester) async {
      final update = _MockUpdateCubit();
      whenListen(
        update,
        const Stream<UpdateState>.empty(),
        initialState: UpdateState(
          phase: UpdatePhase.staged,
          available: UpdateManifest(
            version: Version.parse('1.1.0'),
            bundle: '',
          ),
        ),
      );
      await openOptions(tester, update: update);
      expect(
        find.text('Segno 1.1.0 installs during the restart.'),
        findsOneWidget,
      );
    });

    testWidgets('no staged update, no install line', (tester) async {
      await openOptions(tester);
      expect(find.textContaining('installs during the restart'), findsNothing);
    });

    testWidgets('press while capturing opens refuse and Keep playing idles', (
      tester,
    ) async {
      whenListen(
        looper,
        const Stream<LooperState>.empty(),
        initialState: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 48000)],
        ),
      );
      await openOptions(tester);

      expect(cubit.state.phase, PowerPhase.refuse);
      expect(find.text('Stop the take first'), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsNothing);

      await tester.tap(find.byKey(const Key('power_keep_playing')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.idle);
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(find.byKey(const Key('power_host_child')), findsOneWidget);
      expect(log, isEmpty);
    });

    group('while a performance is recorded (SEG-275)', () {
      setUp(() {
        named();
        whenListen(
          recorder,
          const Stream<PerformanceRecorderState>.empty(),
          initialState: const PerformanceRecorderArmed(
            elapsed: Duration(minutes: 3),
            overrun: false,
          ),
        );
        when(() => recorder.finishTake('/take'))
            .thenAnswer((_) async => log.add('finish'));
        when(() => recorder.takeDelivered(onProgress: any(named: 'onProgress')))
            .thenAnswer((_) async => log.add('stems'));
      });

      testWidgets('press asks one question; Keep recording touches nothing', (
        tester,
      ) async {
        await openOptions(tester);
        expect(find.text('A performance is recording'), findsOneWidget);
        expect(
          find.text('Finish and save it, then switch off?'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('power_shut_down')), findsNothing);
        await tester.tap(find.byKey(const Key('power_keep_recording')));
        await settle(tester);
        expect(find.byKey(const Key('power_dialog')), findsNothing);
        expect(log, isEmpty);
        verifyNever(() => recorder.finishTake(any()));
      });

      testWidgets('Save and shut down finishes it, then halts', (tester) async {
        await openOptions(tester);
        await tester.pump(PowerCubit.turnedHold);
        await tester.tap(find.byKey(const Key('power_save_recording')));
        await settle(tester);
        expect(log, ['finish', 'stop', 'flush', 'stems', 'pedal', 'powerOff']);
        verify(() => session.saveKeepingAudio()).called(1);
      });

      testWidgets('it finishes the performance being recorded at the yes, not '
          'the last one when the panel opened', (tester) async {
        when(() => recorder.finishTake('/later'))
            .thenAnswer((_) async => log.add('finish later'));
        await openOptions(tester);
        when(() => performance.lastTake).thenReturn('/later');
        await tester.pump(PowerCubit.turnedHold);
        await tester.tap(find.byKey(const Key('power_save_recording')));
        await settle(tester);
        expect(log.first, 'finish later');
        expect(log, isNot(contains('finish')));
      });

      testWidgets('Install and restart asks too, and restarts', (tester) async {
        await pumpHost(tester);
        requestRestart(
          tester.element(find.byKey(const Key('power_host_child'))),
        );
        await settle(tester);
        await settle(tester);
        expect(find.text('Finish and save it, then restart?'), findsOneWidget);
        await tester.pump(PowerCubit.turnedHold);
        await tester.tap(find.text('Save and restart'));
        await settle(tester);
        expect(log.last, 'reboot');
      });

      testWidgets('one the full drive stopped is told of with its length, then '
          'Shut down saves the session and halts', (tester) async {
        when(() => performance.stoppedEarlyAt('/take'))
            .thenReturn(const Duration(minutes: 12, seconds: 8));
        await openOptions(tester);
        // It stops by itself under the question.
        when(() => recorder.state).thenReturn(
          const PerformanceRecorderRendering(percent: 0, name: 'take'),
        );
        await tester.pump(PowerCubit.turnedHold);
        await tester.tap(find.byKey(const Key('power_save_recording')));
        await settle(tester);
        await settle(tester);
        expect(find.text('The recording stopped early'), findsOneWidget);
        expect(
          find.text('It is 12:08 long, and it is saved.', findRichText: true),
          findsOneWidget,
        );
        expect(log, ['finish']);
        verifyNever(() => session.saveKeepingAudio());

        await tester.pump(PowerCubit.turnedHold);
        await tester.tap(find.byKey(const Key('power_go_on')));
        await expectClosesShowing(
          tester,
          find.text('The recording stopped early'),
        );
        expect(log, ['finish', 'stop', 'flush', 'stems', 'pedal', 'powerOff']);
        verify(() => session.saveKeepingAudio()).called(1);
      });

      testWidgets('a recording that is not saved says so and stays on', (
        tester,
      ) async {
        when(() => recorder.finishTake('/take'))
            .thenAnswer((_) async => throw StateError(''));
        await openOptions(tester);
        await tester.pump(PowerCubit.turnedHold);
        await tester.tap(find.byKey(const Key('power_save_recording')));
        await settle(tester);
        expect(find.text('Segno is staying on'), findsOneWidget);
        expect(
          find.text(
            'The recording could not be saved, so nothing was switched off.',
          ),
          findsOneWidget,
        );
        expect(log, isEmpty);
      });
    });

    testWidgets('Keep playing closes the refusal showing the refusal, never '
        'Power options (SEG-100)', (tester) async {
      whenListen(
        looper,
        const Stream<LooperState>.empty(),
        initialState: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 48000)],
        ),
      );
      await openOptions(tester);
      // The refusal opens over the frame settle ends on; let it finish.
      await settle(tester);
      expect(find.text('Stop the take first'), findsOneWidget);

      await tester.tap(find.byKey(const Key('power_keep_playing')));
      await expectClosesShowing(tester, find.text('Stop the take first'));
      expect(cubit.state.phase, PowerPhase.idle);
    });

    testWidgets('Stay on and a Retry close Segno is staying on showing it, '
        'never Power options (SEG-100)', (tester) async {
      named();
      stopFails = true;
      await openOptions(tester);
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);
      expect(find.text('Segno is staying on'), findsOneWidget);

      await tester.tap(find.byKey(const Key('power_stay_on')));
      await expectClosesShowing(tester, find.text('Segno is staying on'));
      expect(cubit.state.phase, PowerPhase.idle);

      // A Retry whose save runs: the panel goes as the save starts.
      keys.emitPress();
      await settle(tester);
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);
      stopFails = false;
      final written = Completer<void>();
      when(() => session.saveKeepingAudio()).thenAnswer((_) => written.future);
      await tester.tap(find.byKey(const Key('power_retry')));
      await expectClosesShowing(tester, find.text('Segno is staying on'));
      expect(cubit.state.phase, PowerPhase.saving);
      written.complete();
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.goodbye);
    });

    testWidgets('Cancel pops only the power dialog', (tester) async {
      await openOptions(tester);

      await tester.tap(find.byKey(const Key('power_cancel')));
      await settle(tester);

      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(find.byKey(const Key('power_host_child')), findsOneWidget);
      expect(cubit.state.phase, PowerPhase.idle);
      expect(log, isEmpty);

      keys.emitPress();
      await settle(tester);
      expect(find.byKey(const Key('power_dialog')), findsOneWidget);
      expect(cubit.state.phase, PowerPhase.options);
    });

    testWidgets('scrim and pedal map to Cancel', (tester) async {
      await openOptions(tester);

      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.idle);
      expect(find.byKey(const Key('power_dialog')), findsNothing);

      keys.emitPress();
      await settle(tester);
      pedalEvents.add(const ButtonPressed(PedalButton.recPlay));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.idle);
      expect(log, isEmpty);
    });

    testWidgets('named Shut down saves and halts', (tester) async {
      named();
      await openOptions(tester);

      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);

      expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(cubit.state.phase, PowerPhase.goodbye);
      expect(log, ['stop', 'flush', 'pedal', 'powerOff']);
      verify(() => session.saveKeepingAudio()).called(1);
    });

    testWidgets('the panel goes as the save starts (#1553)', (tester) async {
      named();
      final written = Completer<void>();
      when(() => session.saveKeepingAudio()).thenAnswer((_) => written.future);
      await openOptions(tester);

      await tester.tap(find.byKey(const Key('power_shut_down')));
      await tester.pump();
      await tester.pump();

      expect(cubit.state.phase, PowerPhase.saving);
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      written.complete();
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.goodbye);
    });

    testWidgets('named Restart saves and reboots', (tester) async {
      named();
      await openOptions(tester);

      await tester.tap(find.byKey(const Key('power_restart')));
      await settle(tester);

      expect(cubit.state.phase, PowerPhase.goodbye);
      expect(log, ['stop', 'flush', 'pedal', 'reboot']);
      verify(() => session.saveKeepingAudio()).called(1);
    });

    testWidgets('requestRestart (Install and restart) needs no dialog', (
      tester,
    ) async {
      named();
      await pumpHost(tester);
      await tester.pump();
      requestRestart(tester.element(find.byKey(const Key('power_host_child'))));
      await settle(tester);

      expect(log, ['stop', 'flush', 'pedal', 'reboot']);
      verify(() => session.saveKeepingAudio()).called(1);
    });

    group('empty unnamed session', () {
      late _MockBackingCubit backing;

      setUp(() {
        whenListen(
          looper,
          const Stream<LooperState>.empty(),
          initialState: const LooperState(),
        );
        backing = _MockBackingCubit();
        whenListen(
          backing,
          const Stream<BackingCubitState>.empty(),
          initialState: const BackingCubitState(backing: BackingState()),
        );
      });

      testWidgets('Install and restart reboots with no save', (tester) async {
        await pumpHost(tester, backing: backing);
        await tester.pump();
        requestRestart(
          tester.element(find.byKey(const Key('power_host_child'))),
        );
        await settle(tester);

        expect(cubit.state.phase, PowerPhase.goodbye);
        expect(log, ['stop', 'flush', 'pedal', 'reboot']);
        verifyNever(() => session.saveKeepingAudio());
      });

      testWidgets('Power options says nothing is saved; Shut down halts', (
        tester,
      ) async {
        await openOptions(tester, backing: backing);

        expect(
          find.text(
            'Playback stops. This session is empty, so there is nothing '
            'to save.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('power_shut_down')));
        await settle(tester);

        expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
        expect(find.byKey(const Key('power_dialog')), findsNothing);
        expect(log, ['stop', 'flush', 'pedal', 'powerOff']);
        verifyNever(() => session.saveKeepingAudio());
      });

      testWidgets('a prepared backing is saved', (tester) async {
        final prepared = _MockBackingCubit();
        whenListen(
          prepared,
          const Stream<BackingCubitState>.empty(),
          initialState: const BackingCubitState(
            backing: BackingState(
              prepared: [BackingItem(digest: 'abc', name: 'drums.wav')],
            ),
          ),
        );
        await pumpHost(tester, backing: prepared);
        await tester.pump();
        requestRestart(
          tester.element(find.byKey(const Key('power_host_child'))),
        );
        await settle(tester);

        expect(cubit.state.phase, PowerPhase.goodbye);
        verify(() => session.saveKeepingAudio()).called(1);
      });

      testWidgets('no backing player mounted counts as content', (
        tester,
      ) async {
        await pumpHost(tester);
        await tester.pump();
        requestRestart(
          tester.element(find.byKey(const Key('power_host_child'))),
        );
        await settle(tester);

        expect(cubit.state.phase, PowerPhase.goodbye);
        verify(() => session.saveKeepingAudio()).called(1);
      });

      testWidgets('a take that finishes while Power options is open replaces '
          'the empty line with the save promise', (tester) async {
        final states = StreamController<LooperState>();
        addTearDown(states.close);
        whenListen(looper, states.stream, initialState: const LooperState());
        await openOptions(tester, backing: backing);
        const empty =
            'Playback stops. This session is empty, so there is nothing '
            'to save.';
        expect(find.text(empty), findsOneWidget);

        states.add(_loops);
        await settle(tester);

        expect(find.text(empty), findsNothing);
        expect(
          find.text(
            'Playback stops and this session is saved as New session 1 '
            'first.',
          ),
          findsOneWidget,
        );
      });
    });

    testWidgets('named save failure: Segno is staying on; Stay on idles', (
      tester,
    ) async {
      named();
      when(() => session.saveKeepingAudio()).thenAnswer((_) async {
        when(() => session.state).thenReturn(
          const SessionState(
            currentSessionName: 'set',
            status: SessionStatus.failure,
            errorMessage: 'disk full',
          ),
        );
      });
      await openOptions(tester);

      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);

      expect(cubit.state.phase, PowerPhase.saveFailed);
      expect(find.text('Segno is staying on'), findsOneWidget);
      expect(find.byKey(const Key('power_retry')), findsOneWidget);
      expect(log, ['stop', 'flush']);

      await tester.tap(find.byKey(const Key('power_stay_on')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.idle);
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(log, ['stop', 'flush']);
    });

    testWidgets('a rig saved as its own session: the goodbye names that '
        'session (SEG-138)', (tester) async {
      named();
      when(() => session.saveKeepingAudio()).thenAnswer((_) async {
        when(() => session.state).thenReturn(
          const SessionState(
            currentSessionName: 'New session 5',
            status: SessionStatus.success,
            outcome: SessionOutcome.savedAs,
            savedApart: (session: 'set', changes: 'New session 5'),
          ),
        );
      });
      await openOptions(tester);

      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);

      expect(cubit.state.phase, PowerPhase.goodbye);
      expect(cubit.state.session, 'New session 5');
    });

    testWidgets('a failed save reads the storage, and says when Internal is '
        'nearly full', (tester) async {
      named();
      stopFails = true;
      await pumpHost(tester, lowInternalSpace: true);
      await tester.pump();
      keys.emitPress();
      await settle(tester);
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);

      expect(find.text('Segno is staying on'), findsOneWidget);
      expect(
        find.textContaining('Internal storage is nearly full.'),
        findsOneWidget,
      );
    });

    testWidgets('a switch-off that fails opens Segno is staying on over the '
        'app; Stay on lights the pedal again (SEG-175)', (tester) async {
      named();
      resetFails = true;
      await openOptions(tester);
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);
      expect(find.text('Segno could not switch off.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('power_retry')));
      await settle(tester);
      expect(find.text('Segno could not switch off.'), findsOneWidget);
      expect(log, ['stop', 'flush', 'pedal', 'powerOff', 'pedal', 'powerOff']);

      await tester.tap(find.byKey(const Key('power_stay_on')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.idle);
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(log.last, 'pedal back');
      verify(() => session.saveKeepingAudio()).called(1);
    });

    testWidgets('a save that fails at once keeps Segno is staying on up '
        '(#1553)', (tester) async {
      named();
      stopFails = true;
      await openOptions(tester);
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.saveFailed);
      expect(find.text('Segno is staying on'), findsOneWidget);

      await tester.tap(find.byKey(const Key('power_retry')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.saveFailed);
      expect(find.text('Segno is staying on'), findsOneWidget);
      expect(find.byKey(const Key('power_dialog')), findsOneWidget);
    });

    testWidgets('Install and restart that fails to save opens Stay on / '
        'Retry', (tester) async {
      named();
      when(() => session.saveKeepingAudio()).thenAnswer((_) async {
        when(() => session.state).thenReturn(
          const SessionState(
            currentSessionName: 'set',
            status: SessionStatus.failure,
          ),
        );
      });
      await pumpHost(tester);
      await tester.pump();
      requestRestart(tester.element(find.byKey(const Key('power_host_child'))));
      await settle(tester);

      expect(find.byKey(const Key('power_dialog')), findsOneWidget);
      expect(find.text('Segno is staying on'), findsOneWidget);
      expect(log, ['stop', 'flush']);
    });

    testWidgets('Shut down without saving comes with a take that ends while '
        'Power options are open, and halts with no session save (SEG-176)', (
      tester,
    ) async {
      final takes = StreamController<LooperState>.broadcast();
      final sessions = StreamController<SessionState>.broadcast();
      addTearDown(takes.close);
      addTearDown(sessions.close);
      whenListen(looper, takes.stream, initialState: const LooperState());
      const set = SessionState(
        currentSessionId: 'set',
        currentSessionName: 'set',
        sessions: [SessionSummary(id: 'set', name: 'set')],
      );
      whenListen(session, sessions.stream, initialState: set);
      when(() => session.checkUnsavedChanges()).thenAnswer((_) {
        final state = set.copyWith(unsavedChanges: looper.state.hasContent);
        when(() => session.state).thenReturn(state);
        sessions.add(state);
      });
      await openOptions(tester);
      expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
      expect(find.byKey(const Key('power_discard')), findsNothing);

      takes.add(_loops);
      await settle(tester);
      await tester.tap(find.byKey(const Key('power_discard')));
      await tester.pump(PowerCubit.turnedHold);
      expect(
        find.text('Changes to set since it was last saved are lost.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('power_discard_confirm')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.goodbye);
      expect(cubit.state.savedAt, isNull);
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(log, ['stop', 'flush', 'pedal', 'powerOff']);
      verifyNever(() => session.saveKeepingAudio());
    });

    testWidgets('a tap already on its way does nothing when Power options '
        'show late, after a slow listing', (tester) async {
      named();
      final listed = Completer<void>();
      when(() => session.refreshSessions()).thenAnswer((_) => listed.future);
      await pumpHost(tester);
      await tester.pump();
      keys.emitPress();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.byKey(const Key('power_shut_down')), findsNothing);
      listed.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await tester.pump();
      expect(cubit.state.phase, PowerPhase.options);
      expect(log, isEmpty);

      await tester.pump(PowerCubit.turnedHold);
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await settle(tester);
      expect(cubit.state.phase, PowerPhase.goodbye);
    });

    testWidgets('Power options look for changes again only while they are up', (
      tester,
    ) async {
      named();
      await openOptions(tester);
      clearInteractions(session);
      await tester.pump(const Duration(seconds: 2));
      verify(() => session.checkUnsavedChanges()).called(greaterThan(2));
      verifyNever(() => session.refreshSessions());
      await tester.tap(find.byKey(const Key('power_cancel')));
      await settle(tester);
      clearInteractions(session);
      await tester.pump(const Duration(seconds: 2));
      verifyNever(() => session.checkUnsavedChanges());
    });

    group('unnamed session', () {
      const catalog = [
        SessionSummary(id: 'a', name: 'New session 1'),
        SessionSummary(id: 'b', name: 'New session 2'),
      ];
      late StreamController<SessionState> states;

      void show(SessionState state) {
        when(() => session.state).thenReturn(state);
        states.add(state);
      }

      setUp(() {
        states = StreamController<SessionState>.broadcast();
        addTearDown(states.close);
        whenListen(session, states.stream, initialState: const SessionState());
        when(
          () => session.refreshSessions(),
        ).thenAnswer((_) async => show(const SessionState(sessions: catalog)));
      });

      testWidgets('Power options name the session it is saved as, from a '
          'fresh listing, and Shut down saves it as that with no question', (
        tester,
      ) async {
        when(() => session.saveKeepingAudio()).thenAnswer(
          (_) async => show(
            const SessionState(
              currentSessionId: 'c',
              currentSessionName: 'New session 3',
              sessions: catalog,
            ),
          ),
        );
        await pumpHost(tester);
        await tester.pump();
        await pushUnderlay(tester);
        keys.emitPress();
        await settle(tester);

        const line =
            'Playback stops and this session is saved as New session 3 first.';
        expect(find.text(line), findsOneWidget);

        // The panel opens over the frame settle ends on; let it finish. The
        // line keeps its words while the panel closes over the save.
        await settle(tester);
        await tester.tap(find.byKey(const Key('power_shut_down')));
        await expectClosesShowing(tester, find.text(line), options: true);
        await settle(tester);

        expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
        expect(cubit.state.phase, PowerPhase.goodbye);
        expect(cubit.state.session, 'New session 3');
        expect(log, ['stop', 'flush', 'pedal', 'powerOff']);
        verify(() => session.saveKeepingAudio()).called(1);
        expect(find.byKey(const Key('power_underlay')), findsOneWidget);
      });

      testWidgets('Power options wait for the listing; Cancel by pedal '
          'before it opens nothing', (tester) async {
        final listed = Completer<void>();
        when(() => session.refreshSessions()).thenAnswer((_) => listed.future);
        await openOptions(tester);
        expect(cubit.state.phase, PowerPhase.options);
        expect(find.byKey(const Key('power_dialog')), findsNothing);

        pedalEvents.add(const ButtonPressed(PedalButton.recPlay));
        await settle(tester);
        expect(cubit.state.phase, PowerPhase.idle);
        listed.complete();
        await settle(tester);
        expect(find.byKey(const Key('power_dialog')), findsNothing);
      });

      testWidgets('a listing that fails or hangs still opens Power options', (
        tester,
      ) async {
        when(() => session.refreshSessions())
            .thenAnswer((_) async => throw StateError('no disk'));
        await openOptions(tester);
        expect(find.byKey(const Key('power_dialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('power_cancel')));
        await settle(tester);

        when(() => session.refreshSessions())
            .thenAnswer((_) => Completer<void>().future);
        keys.emitPress();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await settle(tester);
        expect(find.byKey(const Key('power_dialog')), findsOneWidget);
      });

      testWidgets('a save that fails opens Segno is staying on and does '
          'not halt', (tester) async {
        when(() => session.saveKeepingAudio()).thenAnswer(
          (_) async => show(
            const SessionState(
              status: SessionStatus.failure,
              errorMessage: 'disk full',
            ),
          ),
        );
        await openOptions(tester);
        await tester.tap(find.byKey(const Key('power_shut_down')));
        await settle(tester);

        expect(cubit.state.phase, PowerPhase.saveFailed);
        expect(find.text('Segno is staying on'), findsOneWidget);
        expect(log, ['stop', 'flush']);
      });
    });
  });
}
