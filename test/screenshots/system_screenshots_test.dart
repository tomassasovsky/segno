@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/appliance/cubit/visible_area_cubit.dart';
import 'package:segno/appliance/startup/startup_cover.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/view/apply_audio_sheet.dart';
import 'package:segno/audio_setup/view/console/cable_test_dialog.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_cubit.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_screen.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

import '../helpers/helpers.dart';
import '../settings/touch_calibration/fake_touch_calibration_client.dart';

class _MockPedal extends MockCubit<PedalState> implements PedalCubit;

class _MockAudio extends MockCubit<AudioSetupState> implements AudioSetupCubit;

/// The redesign's System screens and Audio interface pages (SEG-236), each
/// at the console's 1920 x 1080, to compare with its board.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  Future<void> pumpScreen(WidgetTester tester, Widget child) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.neon,
        builder: (context, child) =>
            AppTextDefaults(child: child ?? const SizedBox.shrink()),
        home: child,
      ),
    );
  }

  Future<void> shot(WidgetTester tester, String name) => expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/$name.png'),
  );

  group('touch calibration', () {
    Future<void> pumpCalibration(
      WidgetTester tester, {
      VisibleArea area = kWholePanel,
      bool seen = true,
    }) async {
      final areas = VisibleAreaCubit(
        settings: SettingsRepository(store: FakeKeyValueStore()),
      );
      addTearDown(() => unawaited(areas.close()));
      final repository = TouchCalibrationRepository(
        client: FakeTouchCalibrationClient(),
      );
      await pumpScreen(
        tester,
        BlocProvider.value(
          value: areas,
          child: BlocProvider(
            create: (_) => TouchCalibrationCubit(
              calibration: repository,
              guards: GuardRegistry(),
              screen: TouchScreen.main,
              panel: (width: 1920, height: 1080),
              keptArea: area,
              keepArea: (_) async {},
              putBackArea: (_) async {},
              captureTargets: TouchCalibrationPage.mainTargets,
              testTargets: const [],
            )..start(),
            child: const TouchCalibrationView(screen: TouchScreen.main),
          ),
        ),
      );
      await tester.pump();
      // Past the arrows' fade from off to on.
      await tester.pump(const Duration(milliseconds: 300));
      if (!seen) return;
      await tester.tap(find.byKey(const Key('visible_area_next')));
      await tester.pumpAndSettle();
    }

    const boardArea = (left: 14, top: 10, right: 18, bottom: 12);

    testWidgets('SysVisibleArea', (tester) async {
      await pumpCalibration(tester, area: boardArea, seen: false);
      await shot(tester, 'system_visible_area');
    }, skip: !rendersScreenshots);

    testWidgets('SysVisibleArea in Spanish', (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('es')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await pumpCalibration(tester, area: boardArea, seen: false);
      await shot(tester, 'system_visible_area_es');
    }, skip: !rendersScreenshots);

    testWidgets('SysCalibrate inside a visible area', (tester) async {
      await pumpCalibration(
        tester,
        area: (left: 40, top: 60, right: 20, bottom: 30),
      );
      await shot(tester, 'system_calibrate_inside');
    }, skip: !rendersScreenshots);

    for (final locale in ['en', 'es']) {
      testWidgets('the readout, $locale', (tester) async {
        tester.view
          ..physicalSize = const Size(1024, 600)
          ..devicePixelRatio = 1.6;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.localesTestValue = [Locale(locale)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        await tester.pumpWidget(
          ReadoutVisibleAreaFace(
            area: boardArea,
            onActivity: () {},
            onChanged: (_) {},
            onAnswer: ({required next}) {},
          ),
        );
        await tester.pumpAndSettle();
        await shot(tester, 'readout_visible_area_$locale');
      }, skip: !rendersScreenshots);
    }

    testWidgets('SysCalibrate: the second target', (tester) async {
      await pumpCalibration(tester);
      await tester.tapAt(const Offset(120, 120));
      await tester.pump();
      await shot(tester, 'system_calibrate');
    }, skip: !rendersScreenshots);

    testWidgets('SysCalibrateTest: a line drawn', (tester) async {
      await pumpCalibration(tester);
      for (final corner in const [
        Offset(120, 120),
        Offset(1800, 120),
        Offset(1800, 960),
        Offset(120, 960),
      ]) {
        await tester.tapAt(corner);
        await tester.pump();
      }
      await tester.pump();
      // Past the capture's 120 ms fade into the test.
      await tester.pump(const Duration(milliseconds: 200));
      final line = await tester.startGesture(const Offset(413, 313));
      for (final point in const [
        Offset(443, 325),
        Offset(475, 343),
        Offset(507, 365),
        Offset(539, 393),
        Offset(573, 423),
        Offset(609, 453),
      ]) {
        await line.moveTo(point);
      }
      await line.up();
      await tester.pump();
      await shot(tester, 'system_calibrate_test');
    }, skip: !rendersScreenshots);

    testWidgets('the capture fading into the test, frame by frame', (
      tester,
    ) async {
      await pumpCalibration(tester);
      for (final corner in const [
        Offset(120, 120),
        Offset(1800, 120),
        Offset(1800, 960),
      ]) {
        await tester.tapAt(corner);
        await tester.pump();
      }
      var frame = 0;
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(microseconds: 16667));
          await shot(
            tester,
            'anim/calibration_fade/frame_${(frame++).toString().padLeft(4, '0')}',
          );
        }
      }

      await frames(10);
      await tester.tapAt(const Offset(120, 960));
      await frames(30);
    }, skip: !rendersScreenshots);
  });

  group('audio interface sheets', () {
    const changes = <AudioSettingChange>[
      (label: 'Buffer size', was: '128', now: '64 samples'),
      (label: 'Longest loop', was: '1 min', now: '4 min'),
    ];

    Future<BuildContext> ground(WidgetTester tester) async {
      await pumpScreen(
        tester,
        ColoredBox(
          key: const Key('audio_ground'),
          color: SystemPalette.standard.ground,
          child: const SizedBox.expand(),
        ),
      );
      return tester.element(find.byKey(const Key('audio_ground')));
    }

    testWidgets('AudioApply', (tester) async {
      final context = await ground(tester);
      unawaited(showApplyAudioSheet(context, changes: changes));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await shot(tester, 'audio_apply');
    }, skip: !rendersScreenshots);

    testWidgets('AudioCable', (tester) async {
      final audio = _MockAudio();
      const state = AudioSetupState(
        measurePhase: MeasurePhase.cable,
        measureOutput: 3,
        measureInput: 2,
        engineStatus: EngineStatus(inputChannels: 18, outputChannels: 20),
      );
      whenListen(
        audio,
        const Stream<AudioSetupState>.empty(),
        initialState: state,
      );
      await pumpScreen(
        tester,
        BlocProvider<AudioSetupCubit>.value(
          value: audio,
          child: ColoredBox(
            key: const Key('audio_ground'),
            color: SystemPalette.standard.ground,
            child: const SizedBox.expand(),
          ),
        ),
      );
      unawaited(
        showCableTestDialog(
          tester.element(find.byKey(const Key('audio_ground'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await shot(tester, 'audio_cable');
    }, skip: !rendersScreenshots);

    testWidgets('the apply sheet, frame by frame', (tester) async {
      final context = await ground(tester);
      var frame = 0;
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(microseconds: 16667));
          await shot(
            tester,
            'anim/audio_apply/frame_${(frame++).toString().padLeft(4, '0')}',
          );
        }
      }

      await frames(6);
      unawaited(showApplyAudioSheet(context, changes: changes));
      await frames(30);
      Navigator.of(context).pop(false);
      await frames(24);
    }, skip: !rendersScreenshots);

    testWidgets('Start test turning into Measuring, frame by frame', (
      tester,
    ) async {
      final audio = _MockAudio();
      const ready = AudioSetupState(
        measurePhase: MeasurePhase.cable,
        measureOutput: 3,
        measureInput: 2,
        engineStatus: EngineStatus(inputChannels: 18, outputChannels: 20),
      );
      final states = StreamController<AudioSetupState>();
      addTearDown(states.close);
      whenListen(audio, states.stream, initialState: ready);
      await pumpScreen(
        tester,
        BlocProvider<AudioSetupCubit>.value(
          value: audio,
          child: ColoredBox(
            key: const Key('audio_ground'),
            color: SystemPalette.standard.ground,
            child: const SizedBox.expand(),
          ),
        ),
      );
      unawaited(
        showCableTestDialog(
          tester.element(find.byKey(const Key('audio_ground'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      var frame = 0;
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(microseconds: 16667));
          await shot(
            tester,
            'anim/cable_button/frame_${(frame++).toString().padLeft(4, '0')}',
          );
        }
      }

      await frames(6);
      states.add(ready.copyWith(measurePhase: MeasurePhase.running));
      await frames(24);
      states.add(ready.copyWith(measurePhase: MeasurePhase.noReturn));
      await frames(24);
    }, skip: !rendersScreenshots);
  });

  group('startup', () {
    Future<StreamController<PedalState>> pumpStartup(
      WidgetTester tester,
    ) async {
      final pedal = _MockPedal();
      final audio = _MockAudio();
      final pedalStates = StreamController<PedalState>();
      addTearDown(pedalStates.close);
      whenListen(pedal, pedalStates.stream, initialState: const PedalState());
      whenListen(
        audio,
        const Stream<AudioSetupState>.empty(),
        initialState: const AudioSetupState(
          engineStatus: EngineStatus(deviceName: 'Scarlett 18i20'),
        ),
      );
      await pumpScreen(
        tester,
        MultiBlocProvider(
          providers: [
            BlocProvider<PedalCubit>.value(value: pedal),
            BlocProvider<AudioSetupCubit>.value(value: audio),
          ],
          child: const StartupCover(
            child: ColoredBox(color: Color(0xFF16161B)),
          ),
        ),
      );
      return pedalStates;
    }

    testWidgets('SysStartup: waiting on the pedals', (tester) async {
      await pumpStartup(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await shot(tester, 'system_startup');
    }, skip: !rendersScreenshots);

    testWidgets('the pedals answering and the cover fading, frame by frame', (
      tester,
    ) async {
      final pedalStates = await pumpStartup(tester);
      var frame = 0;
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(microseconds: 16667));
          await shot(
            tester,
            'anim/startup/frame_${(frame++).toString().padLeft(4, '0')}',
          );
        }
      }

      await frames(30);
      pedalStates.add(const PedalState(status: PedalLinkStatus.connected));
      await frames(45);
    }, skip: !rendersScreenshots);
  });
}
