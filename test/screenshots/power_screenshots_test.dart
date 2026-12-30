@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_dialog.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/appliance/power_off/power_goodbye.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// Pen 32's five Power screens on the main screen (Power options, Saving,
/// Save failed, Safe to switch off and Restarting) and the Track display's
/// faces. No real halt is invoked.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  Future<void> pumpFace(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(1920, 1080),
    double pixelRatio = 1,
    Locale? locale,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = pixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        theme: AppTheme.neon,
        builder: (context, child) =>
            AppTextDefaults(child: child ?? const SizedBox.shrink()),
        home: Scaffold(body: child),
      ),
    );
  }

  PowerCubit cubit({bool resetFails = false}) => PowerCubit(
    log: silentLog,
    stopTransport: () {},
    flush: ({required retry}) {},
    storage: PowerStorage(),
    guards: GuardRegistry(),
    pedalGoodbye: () {},
    pedalResume: () {},
    powerOff: () async {},
    reboot: () async {
      if (resetFails) throw StateError('helper');
    },
    updateInstalling: () async => false,
    markHold: Duration.zero,
  );

  /// Pumps the console's ground and opens the power sheet over it, as the
  /// host does: SysPower and SysSaveFailed draw the whole screen.
  Future<void> openSheet(
    WidgetTester tester,
    PowerCubit power, {
    PowerSnapshot snapshot = _snapshot,
    String? stagedUpdate,
    UpdateInstall? updateInstall,
    StorageCubit? storage,
    Locale? locale,
  }) async {
    await pumpFace(
      tester,
      locale: locale,
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: power),
          if (storage == null)
            BlocProvider(create: (_) => testStorageCubit())
          else
            BlocProvider.value(value: storage),
        ],
        child: ColoredBox(
          key: const Key('power_ground'),
          color: SystemPalette.standard.ground,
          child: const SizedBox.expand(),
        ),
      ),
    );
    unawaited(
      showPowerDialog(
        tester.element(find.byKey(const Key('power_ground'))),
        recording: () => _recording,
        snapshot: () => snapshot,
        save: () async {},
        stagedUpdate: () => stagedUpdate,
        updateInstall: () => updateInstall,
      ),
    );
  }

  const named = PowerSnapshot(currentSessionName: 'friday-set', unsaved: true);
  const unnamed = PowerSnapshot(
    automaticName: 'New session 5',
    unsaved: true,
    savedBefore: false,
  );
  // Large text leaves these faces as they are: it grows only text under 24 px.
  for (final (suffix, locale) in [('', null), ('_es', const Locale('es'))]) {
    Future<void> shoot(WidgetTester tester, String name) async {
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/$name$suffix.png'),
      );
    }

    for (final (session, snapshot, stagedUpdate) in [
      ('named', named, null),
      ('nothing_to_save', _snapshot, null),
      ('staged_update', named, '1.1.0'),
      ('unnamed', unnamed, '1.1.0'),
    ]) {
      testWidgets('Power options, $session$suffix', (tester) async {
        final power = cubit()..press(snapshot);
        addTearDown(power.close);
        await openSheet(
          tester,
          power,
          snapshot: snapshot,
          stagedUpdate: stagedUpdate,
          locale: locale,
        );
        await shoot(tester, 'power_options_$session');
        expect(
          tester.getSize(find.byKey(const Key('power_dialog'))),
          Size(1080, stagedUpdate == null ? 480 : 524),
        );
      }, skip: !rendersScreenshots);
    }

    for (final (session, snapshot) in [('', named), ('_unnamed', unnamed)]) {
      testWidgets('Shut down without saving$session$suffix', (tester) async {
        final power = cubit()..press(snapshot);
        addTearDown(power.close);
        await openSheet(tester, power, snapshot: snapshot, locale: locale);
        await tester.pump(PowerCubit.turnedHold);
        power.askToDiscard();
        await shoot(tester, 'power_discard$session');
        expect(
          tester.getSize(find.byKey(const Key('power_dialog'))),
          const Size(1080, 480),
        );
      }, skip: !rendersScreenshots);
    }

    for (final (name, snapshot, install) in [
      ('power_take_refusal', const PowerSnapshot(takeInFlight: true), null),
      (
        'power_transfer_refusal',
        const PowerSnapshot(transferInFlight: true),
        null,
      ),
      (
        'power_update_refusal',
        const PowerSnapshot(updateInFlight: true),
        (version: '1.1.0', percent: 62),
      ),
      (
        'power_update_refusal_no_progress',
        const PowerSnapshot(updateInFlight: true),
        null,
      ),
    ]) {
      testWidgets('$name$suffix', (tester) async {
        final power = cubit()..press(snapshot);
        addTearDown(power.close);
        await openSheet(tester, power, updateInstall: install, locale: locale);
        await shoot(tester, name);
      }, skip: !rendersScreenshots);
    }

    testWidgets('Save failed: Segno is staying on$suffix', (tester) async {
      final power = cubit()
        ..shutDown(_snapshot, save: () async => throw StateError('disk full'));
      addTearDown(power.close);
      await openSheet(tester, power, locale: locale);
      await tester.pump();
      expect(power.state.phase, PowerPhase.saveFailed);
      await shoot(tester, 'power_save_failed');
    }, skip: !rendersScreenshots);
  }

  const recording = PowerSnapshot(
    currentSessionName: 'friday-set',
    recording: true,
  );
  for (final (suffix, locale) in [('', null), ('_es', const Locale('es'))]) {
    for (final action in PowerAction.values) {
      final name = 'power_recording_${action.name}$suffix';
      testWidgets(name, (tester) async {
        final power = cubit();
        addTearDown(power.close);
        if (action == PowerAction.shutDown) {
          power.press(recording);
        } else {
          power.restart(recording, save: () async {});
        }
        await openSheet(tester, power, snapshot: recording, locale: locale);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/$name.png'),
        );
      }, skip: !rendersScreenshots);
    }
    for (final action in PowerAction.values) {
      final name = 'power_recording_stopped_${action.name}$suffix';
      testWidgets(name, (tester) async {
        final power = cubit();
        addTearDown(power.close);
        if (action == PowerAction.shutDown) {
          power.press(recording);
        } else {
          power.restart(recording, save: () async {});
        }
        await tester.pump(PowerCubit.turnedHold);
        power.saveRecording(
          recording,
          save: () async {},
          recording: PowerRecording(
            take: 'take',
            finish: () async => const Duration(minutes: 12, seconds: 8),
            deliver: (_) async {},
          ),
        );
        await openSheet(tester, power, snapshot: recording, locale: locale);
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.recordingStopped);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/$name.png'),
        );
      }, skip: !rendersScreenshots);
    }
    for (final (name, error) in const [
      ('power_recording_failed', PerformanceTakeNotSaved('take')),
      (
        'power_recording_drive_lost',
        PerformanceTakeNotSaved('take', driveLost: true),
      ),
      (
        'power_recording_incomplete',
        PerformanceTakeNotSaved('take', writeFailed: true),
      ),
    ]) {
      testWidgets('$name$suffix', (tester) async {
        final power = cubit()..press(recording);
        await tester.pump(PowerCubit.turnedHold);
        power.saveRecording(
          recording,
          save: () async {},
          recording: PowerRecording(
            take: 'take',
            finish: () async => throw error,
            deliver: (_) async {},
          ),
        );
        addTearDown(power.close);
        await openSheet(tester, power, snapshot: recording, locale: locale);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(power.state.phase, PowerPhase.saveFailed);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/$name$suffix.png'),
        );
      }, skip: !rendersScreenshots);
    }
    for (final (name, step, percent) in [
      ('power_saving_recording', PowerStep.finishRecording, null),
      ('power_saving_stems', PowerStep.renderStems, 40),
    ]) {
      testWidgets('$name$suffix', (tester) async {
        await pumpFace(
          tester,
          locale: locale,
          PowerGoodbye(
            state: PowerState(
              phase: PowerPhase.saving,
              action: PowerAction.shutDown,
              step: step,
              session: 'friday-set',
              slow: true,
              recording: true,
              stemsPercent: percent,
            ),
          ),
        );
        await expectLater(
          find.byType(PowerGoodbye),
          matchesGoldenFile('goldens/$name$suffix.png'),
        );
      }, skip: !rendersScreenshots);
    }
  }

  testWidgets('Restart failed: Segno is staying on', (tester) async {
    final power = cubit(resetFails: true)
      ..restart(_snapshot, save: () async {});
    addTearDown(power.close);
    await openSheet(tester, power);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(power.state.phase, PowerPhase.resetFailed);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/power_reset_failed.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Save failed with Internal nearly full', (tester) async {
    final storage = testStorageCubit(low: true);
    addTearDown(storage.close);
    await storage.refresh();
    final power = cubit()
      ..shutDown(_snapshot, save: () async => throw StateError('disk full'));
    addTearDown(power.close);
    await openSheet(tester, power, storage: storage);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/power_save_failed_low_storage.png'),
    );
  }, skip: !rendersScreenshots);

  // SEG-236: the power sheet opening (160 ms) and closing (120 ms), and the
  // running step's ring on Saving, at 60 frames a second for the review
  // videos.
  testWidgets('the power sheet, frame by frame', (tester) async {
    final power = cubit()..press(_snapshot);
    addTearDown(power.close);
    await pumpFace(
      tester,
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: power),
          BlocProvider(create: (_) => testStorageCubit()),
        ],
        child: ColoredBox(
          key: const Key('power_ground'),
          color: SystemPalette.standard.ground,
          child: const SizedBox.expand(),
        ),
      ),
    );
    var index = 0;
    Future<void> run(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(microseconds: 16667));
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/anim/power_sheet/frame_${(index++).toString().padLeft(4, '0')}.png',
          ),
        );
      }
    }

    await run(10);
    final navigator = Navigator.of(
      tester.element(find.byKey(const Key('power_ground'))),
    );
    unawaited(
      showPowerDialog(
        tester.element(find.byKey(const Key('power_ground'))),
        recording: () => _recording,
        snapshot: () => _snapshot,
        save: () async {},
      ),
    );
    await run(50);
    navigator.pop();
    await run(30);
  }, skip: !rendersScreenshots);

  testWidgets('the saving ring, frame by frame', (tester) async {
    await pumpFace(
      tester,
      const PowerGoodbye(
        state: PowerState(
          phase: PowerPhase.saving,
          action: PowerAction.shutDown,
          step: PowerStep.writeSession,
          session: 'friday-set',
          slow: true,
        ),
      ),
    );
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(microseconds: 16667));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/anim/power_saving/frame_${i.toString().padLeft(4, '0')}.png',
        ),
      );
    }
  }, skip: !rendersScreenshots);

  final savedAt = DateTime(2026, 11, 2, 21, 47);
  for (final (name, state) in [
    (
      'power_saving',
      const PowerState(
        phase: PowerPhase.saving,
        action: PowerAction.shutDown,
        step: PowerStep.writeSession,
        session: 'friday-set',
        slow: true,
      ),
    ),
    (
      'power_safe_to_switch_off',
      PowerState(
        phase: PowerPhase.goodbye,
        action: PowerAction.shutDown,
        session: 'friday-set',
        savedAt: savedAt,
      ),
    ),
    (
      'power_restarting',
      PowerState(
        phase: PowerPhase.goodbye,
        action: PowerAction.restart,
        session: 'friday-set',
        savedAt: savedAt,
      ),
    ),
  ]) {
    testWidgets(name, (tester) async {
      await pumpFace(tester, PowerGoodbye(state: state, stagedUpdate: '1.1.0'));
      await expectLater(
        find.byType(PowerGoodbye),
        matchesGoldenFile('goldens/$name.png'),
      );
    }, skip: !rendersScreenshots);
  }

  for (final (name, readout) in [
    (
      'power_readout_saving',
      const PerformanceReadout(
        goodbye: ReadoutGoodbye.saving,
        savingStep: ReadoutSavingStep.writeSession,
        savingProgress: 0.5,
      ),
    ),
    (
      'power_readout_saving_stems',
      const PerformanceReadout(
        goodbye: ReadoutGoodbye.saving,
        savingStep: ReadoutSavingStep.renderStems,
        savingProgress: 0.7,
      ),
    ),
    (
      'power_readout_safe_to_switch_off',
      const PerformanceReadout(goodbye: ReadoutGoodbye.safeToSwitchOff),
    ),
    (
      'power_readout_restarting',
      const PerformanceReadout(goodbye: ReadoutGoodbye.restarting),
    ),
  ]) {
    testWidgets(name, (tester) async {
      // The 7" panel: 1024x600 at the console's pixel ratio.
      await pumpFace(
        tester,
        ReadoutGoodbyeFace(readout: readout),
        size: const Size(1024, 600),
        pixelRatio: 1.6,
      );
      await expectLater(
        find.byType(ReadoutGoodbyeFace),
        matchesGoldenFile('goldens/$name.png'),
      );
    }, skip: !rendersScreenshots);
  }
}

const _snapshot = PowerSnapshot(currentSessionName: 'friday-set');

final _recording = PowerRecording(
  take: 'take',
  finish: () async => null,
  deliver: (_) async {},
);
