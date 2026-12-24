@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/view/audio_interface_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/page_transitions.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/free_drives_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

import '../helpers/screenshot_fonts.dart';
import '../settings/view/destination_harness.dart';

class _MockStorage extends Mock implements StorageRepository;

class _MockUsb extends MockCubit<UsbUpdateState> implements UsbUpdateCubit;

class _MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

class _MockPowerCubit extends MockCubit<PowerState> implements PowerCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockRecorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

/// The board's interfaces: a Scarlett in use, a Babyface and the built-in
/// pair.
const _devices = <AudioDevice>[
  AudioDevice(
    id: 'scarlett-out',
    name: 'Scarlett 18i20',
    isDefault: false,
    isInput: false,
    outputChannels: 20,
  ),
  AudioDevice(
    id: 'scarlett-in',
    name: 'Scarlett 18i20',
    isDefault: false,
    isInput: true,
    inputChannels: 18,
  ),
  AudioDevice(
    id: 'babyface-out',
    name: 'Babyface Pro',
    isDefault: false,
    isInput: false,
    outputChannels: 12,
  ),
  AudioDevice(
    id: 'babyface-in',
    name: 'Babyface Pro',
    isDefault: false,
    isInput: true,
    inputChannels: 12,
  ),
  AudioDevice(
    id: 'builtin-out',
    name: 'Built-in audio',
    isDefault: true,
    isInput: false,
    outputChannels: 2,
  ),
  AudioDevice(
    id: 'builtin-in',
    name: 'Built-in audio',
    isDefault: true,
    isInput: true,
    inputChannels: 2,
  ),
];

/// SysAbout, SysUsbUpdate and AudioChoose on the Setup kit. Renders only
/// with `--update-goldens`, like the other suites here.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(resetSegnoNavigatorForTest);

  Future<void> shot(WidgetTester tester, String name) => expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/$name.png'),
  );

  testWidgets('SysAbout', (tester) async {
    final link = FakePedalLink();
    await DestinationHarness().pump(
      tester,
      factsClient: FakeConsoleFactsClient(latency: Duration.zero),
      pedalLink: link,
      audioState: const AudioSetupState(
        engineStatus: EngineStatus(
          isConnected: true,
          deviceName: 'Scarlett 18i20',
          sampleRate: 48000,
          bufferFrames: 128,
        ),
      ),
      updateState: UpdateState(
        channel: 'production',
        currentVersion: Version(2, 4, 0),
      ),
    );
    link.hello(firmwareMajor: 3, firmwareMinor: 2);
    unawaited(openAboutSettings());
    await tester.pumpAndSettle();
    await shot(tester, 'system_about');
    await tester.pump(const Duration(seconds: 10));
  }, skip: !rendersScreenshots);

  group('SysUsbUpdate', () {
    final newer = UsbUpdatePackage(
      generation: 1,
      path: '/media/1/segno-2.5.0.raucb',
      sizeBytes: 84 * 1024 * 1024,
      version: Version(2, 5, 0),
    );
    final older = UsbUpdatePackage(
      generation: 1,
      path: '/media/1/segno-2.3.0.raucb',
      sizeBytes: 80 * 1024 * 1024,
      version: Version(2, 3, 0),
    );

    Future<void> pump(
      WidgetTester tester,
      UsbUpdateState state, {
      bool sheet = false,
    }) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final usb = _MockUsb();
      whenListen(
        usb,
        const Stream<UsbUpdateState>.empty(),
        initialState: state,
      );
      final update = _MockUpdateCubit();
      whenListen(
        update,
        const Stream<UpdateState>.empty(),
        initialState: UpdateState(currentVersion: Version(2, 4, 0)),
      );
      final power = _MockPowerCubit();
      whenListen(
        power,
        const Stream<PowerState>.empty(),
        initialState: const PowerState(),
      );
      final looper = _MockLooperBloc();
      whenListen(
        looper,
        const Stream<LooperState>.empty(),
        initialState: const LooperState(),
      );
      final recorder = _MockRecorder();
      whenListen(
        recorder,
        const Stream<PerformanceRecorderState>.empty(),
        initialState: const PerformanceRecorderIdle(),
      );
      final session = _MockSessionCubit();
      whenListen(
        session,
        const Stream<SessionState>.empty(),
        initialState: const SessionState(),
      );
      final storage = _MockStorage();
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
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<UsbUpdateCubit>.value(value: usb),
            BlocProvider<UpdateCubit>.value(value: update),
            BlocProvider<PowerCubit>.value(value: power),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider(
              create: (_) =>
                  FreeDrivesCubit(storage: storage, guards: GuardRegistry()),
            ),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.neon,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                AppTextDefaults(child: child ?? const SizedBox.shrink()),
            home: sheet
                ? const SetupSheetPage(child: UsbUpdateView())
                : const UsbUpdateView(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('two packages, the newer picked', (tester) async {
      await pump(
        tester,
        UsbUpdateState(
          phase: UsbUpdatePhase.list,
          driveLabel: 'SEGNO USB',
          packages: [newer, older],
        ),
      );
      await shot(tester, 'system_usb_update');
    }, skip: !rendersScreenshots);

    // Appearance › Setup opens as › Sheet: the page at full size in the
    // sheet, its body scrolling.
    testWidgets('in the Setup sheet', (tester) async {
      await pump(
        tester,
        UsbUpdateState(
          phase: UsbUpdatePhase.list,
          driveLabel: 'SEGNO USB',
          packages: [newer, older],
        ),
        sheet: true,
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_sheet_usb_update.png'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('an install held for a recording', (tester) async {
      await pump(
        tester,
        UsbUpdateState(
          phase: UsbUpdatePhase.waiting,
          driveLabel: 'SEGNO USB',
          packages: [newer, older],
          chosen: newer,
        ),
      );
      await shot(tester, 'system_usb_update_waiting');
    }, skip: !rendersScreenshots);

    testWidgets('a package ready to install', (tester) async {
      await pump(
        tester,
        UsbUpdateState(
          phase: UsbUpdatePhase.staged,
          driveLabel: 'SEGNO USB',
          packages: [newer, older],
          chosen: newer,
        ),
      );
      await shot(tester, 'system_usb_update_staged');
    }, skip: !rendersScreenshots);

    testWidgets('a package that could not be verified', (tester) async {
      await pump(
        tester,
        UsbUpdateState(
          phase: UsbUpdatePhase.failed,
          error: UsbUpdateError.unverified,
          driveLabel: 'SEGNO USB',
          packages: [newer, older],
        ),
      );
      await shot(tester, 'system_usb_update_unverified');
    }, skip: !rendersScreenshots);
  });

  group('AudioChoose', () {
    Future<void> open(WidgetTester tester) async {
      await DestinationHarness().pump(
        tester,
        audioState: const AudioSetupState(
          devices: _devices,
          playbackDeviceId: 'scarlett-out',
          captureDeviceId: 'scarlett-in',
        ),
      );
      segnoNavigatorKey.currentState!.push(
        desktopPageRoute<void>((_) => const AudioInterfacePage()),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('the Babyface picked, the Scarlett in use', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('audio_device_option_1')));
      await tester.pumpAndSettle();
      await shot(tester, 'system_audio_choose');
    }, skip: !rendersScreenshots);

    testWidgets('a pick, frame by frame', (tester) async {
      await open(tester);
      var frame = 0;
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(microseconds: 16667));
          await shot(
            tester,
            'anim/audio_choose/frame_${(frame++).toString().padLeft(4, '0')}',
          );
        }
      }

      await frames(8);
      await tester.tap(find.byKey(const Key('audio_device_option_1')));
      await frames(20);
      await tester.tap(find.byKey(const Key('audio_device_option_2')));
      await frames(20);
    }, skip: !rendersScreenshots);
  });
}
