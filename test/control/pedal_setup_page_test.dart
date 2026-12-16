import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_led_labels.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/console_pedal_layout.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_map.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_audio_engine.dart';
import '../helpers/fake_click_mode_control.dart';
import '../helpers/fake_click_volume_control.dart';
import '../helpers/fake_decay_control.dart';
import '../helpers/fake_one_shot_control.dart';
import '../helpers/fake_record_length_control.dart';
import '../helpers/fake_record_start_control.dart';
import '../helpers/fake_record_timing_control.dart';
import '../helpers/test_fade_settings.dart';
import '../helpers/test_log.dart';
import '../helpers/test_mix_settings.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

class _ControlledStore extends FakeKeyValueStore {
  Completer<void>? pending;

  /// Refuses a new setup. Writing back the stored one, which is how the
  /// repository restores its checkpoint after a refusal, still succeeds.
  bool refuse = false;
  bool failRestore = false;
  int failedWrites = 0;
  Completer<void>? loading;

  @override
  Future<String?> getString(String key) async {
    if (key == 'pedal.setup') await loading?.future;
    return await super.getString(key);
  }

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'pedal.setup') {
      if (failRestore) {
        if (failedWrites++ == 0) await super.setString(key, value);
        throw StateError('storage refuses checkpoint restore');
      }
      await pending?.future;
      if (refuse && value != values[key]) {
        throw Exception('storage unavailable');
      }
    }
    await super.setString(key, value);
  }
}

/// Track setup keeps changes local until storage confirms Save.
void main() {
  late _MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late SettingsRepository settings;
  late _ControlledStore store;
  late ControlCubit control;
  late TracksCubit tracks;
  late PedalRepository pedal;

  setUp(() {
    looper = _MockLooperRepository();
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.laneCount(any())).thenReturn(1);
    looperStates = StreamController<LooperState>.broadcast();
    store = _ControlledStore();
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.monitorChanges).thenAnswer((_) => const Stream.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.outputEffects(any())).thenReturn(const []);
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.state).thenReturn(
      LooperState(
        tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
        status: const EngineStatus(sampleRate: 48000),
      ),
    );
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.allTrackChains()).thenReturn(const {});
    when(() => looper.trackChainEnabled(any())).thenReturn(true);
    when(() => looper.setMasterGain(any())).thenReturn(EngineResult.ok);
  });

  tearDown(() async {
    await looperStates.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    bool preload = true,
    VoidCallback? onStage,
    InteractionMode mode = InteractionMode.record,
  }) async {
    settings = SettingsRepository(store: store);
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: FakeAudioEngine(),
      exportsRoot: () async => '.',
    );
    addTearDown(performance.dispose);
    final mixSettings = testMixSettings(looper, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    pedal = PedalRepository(NoopPedalLink());
    final pedalCubit = PedalCubit(pedal: pedal);
    addTearDown(() => unawaited(pedalCubit.close()));
    final ownedFade = testFadeSettings();
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: FxChainPersistence(looper: looper),
      looper: looper,
      mixSettings: mixSettings,
      pedal: pedal,
      settings: settings,
      performance: performance,
      fadeSettings: ownedFade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: ownedFade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    tracks = TracksCubit(settings: settings);
    // unawaited: awaiting a cubit close inside a testWidgets body deadlocks
    // on the binding's stream cancellation (flutter/flutter#139870).
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(tracks.close()));
    if (preload) await control.load();
    control.setMode(mode);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          extensions: [
            SurfaceTheme.dark,
            routingGraphThemeFromSurface(SurfaceTheme.dark),
            SpacingTheme.standard,
            NoticeTheme.standard,
          ],
        ),
        home: RepositoryProvider<LooperRepository>.value(
          value: looper,
          child: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: control),
              BlocProvider.value(value: pedalCubit),
              BlocProvider.value(value: tracks),
            ],
            child: PedalSetupPage(onStage: onStage),
          ),
        ),
      ),
    );
    if (preload) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> choose(
    WidgetTester tester, {
    required Key field,
    required String group,
    required String choice,
  }) async {
    await tester.tap(find.byKey(field));
    await tester.pumpAndSettle();
    final tab = find.byKey(Key('pedal_choice_group_$group'));
    if (tab.evaluate().isNotEmpty) {
      await tester.tap(tab);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(Key('pedal_choice_$choice')));
    await tester.pumpAndSettle();
  }

  const press = Key('pedal_setup_press');
  const hold = Key('pedal_setup_hold');
  const save = Key('pedal_setup_save');
  const cancel = Key('pedal_setup_cancel');

  group('the content box (#1590 SET-1, SET-6)', () {
    testWidgets('Press and Hold end at the content edge', (tester) async {
      await pump(tester);
      expect(
        tester.getTopLeft(find.byKey(const Key('loop_settings_title'))).dx,
        32,
      );
      expect(tester.getRect(find.byKey(hold)).right, 1920 - 32);
      expect(
        tester.getSize(find.byKey(press)).width,
        tester.getSize(find.byKey(hold)).width,
      );
    });

    testWidgets('the LED colour wells fill the row to the content edge', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('pedal_setup_context_leds')));
      await tester.pumpAndSettle();
      final wells = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'pedal_led_state_',
            ),
      );
      expect(wells, findsWidgets);
      final right = [
        for (final element in wells.evaluate())
          tester.getRect(find.byWidget(element.widget)).right,
      ].reduce((a, b) => a > b ? a : b);
      expect(right, 1920 - 32);
    });
  });

  group('Track controls', () {
    testWidgets('opens on MODE, the one switch with both gestures free', (
      tester,
    ) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('pedal_setup_selected')))
            .data,
        'MODE',
      );
      // The accepted default keeps short Mute and held Custom separate.
      expect(find.text(l10n.actionModeMute), findsOneWidget);
      expect(find.text(l10n.actionModeCustom), findsOneWidget);
    });

    testWidgets('Press and Hold sit a spacing token apart (#1590 PED-3)', (
      tester,
    ) async {
      await pump(tester);
      expect(
        tester.getTopLeft(find.byKey(hold)).dx -
            tester.getTopRight(find.byKey(press)).dx,
        SpacingTheme.standard.xl,
      );
    });

    testWidgets('each cap is centred where the foot views draw its pedal '
        '(#1590 FT-4)', (tester) async {
      await pump(tester);
      for (final button in [
        ...ConsolePedalLayout.rearRow,
        ...ConsolePedalLayout.frontRow,
      ]) {
        expect(
          tester
              .getCenter(find.byKey(Key('pedal_setup_cap_${button.name}')))
              .dx,
          closeTo(960 + ConsolePedalLayout.centreOffset(button), 0.5),
          reason: button.name,
        );
      }
    });

    testWidgets('the bank letter sits beside the BANK pedal, clear of its '
        'art (#1590 PED-1)', (tester) async {
      await pump(tester);
      final cap = find.byKey(const Key('pedal_setup_cap_bank'));
      final letter = tester.getRect(
        find.descendant(of: cap, matching: find.text('A')),
      );
      final slot = tester.getRect(cap);
      expect(letter.left, slot.right + SpacingTheme.standard.sm);
    });

    testWidgets('the fixed switches are dimmed and refuse the tap', (
      tester,
    ) async {
      await pump(tester);
      for (final button in [
        PedalButton.stop,
        PedalButton.undo,
        PedalButton.clear,
        PedalButton.bank,
      ]) {
        await tester.tap(
          find.byKey(Key('pedal_setup_cap_${button.name}')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AppText>(find.byKey(const Key('pedal_setup_selected')))
              .data,
          'MODE',
          reason: button.name,
        );
      }
    });

    testWidgets('the four track caps are edited as one group', (tester) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      await tester.tap(find.byKey(const Key('pedal_setup_cap_track3')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('pedal_setup_selected')))
            .data,
        l10n.pedalSetupTrackGroup,
      );
      expect(find.text(l10n.actionArmOverdub), findsOneWidget);
    });

    testWidgets('Save applies the draft through the cubit and persists it', (
      tester,
    ) async {
      await pump(tester);
      expect(control.state.pedalSetup.modePress, InteractionMode.mute);

      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      // Nothing has reached the rig yet: the edit is a draft.
      expect(control.state.pedalSetup.modePress, InteractionMode.mute);

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      expect(
        await settings.loadPedalSetup(),
        control.state.pedalSetup.encode(),
      );
    });

    testWidgets('Cancel discards the draft', (tester) async {
      await pump(tester);
      await choose(tester, field: hold, group: 'modes', choice: 'none');
      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.modeHold, InteractionMode.custom);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(find.text(l10n.actionModeCustom), findsOneWidget);
    });

    testWidgets('Save and Cancel are inert until something is edited', (
      tester,
    ) async {
      await pump(tester);
      expect(tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap, isNull);
      expect(
        tester.widget<LoopOutlinedButton>(find.byKey(cancel)).onTap,
        isNull,
      );
    });
  });

  Future<void> openCustom(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('pedal_setup_context_custom')));
    await tester.pumpAndSettle();
  }

  group('Custom controls', () {
    testWidgets('the Sessions tab offers New session and Save session, and one '
        'is assigned from it (#1910)', (tester) async {
      await pump(tester);
      await openCustom(tester);
      await tester.tap(find.byKey(press));
      await tester.pumpAndSettle();
      // The tab strip scrolls sideways, and Sessions is past its edge.
      final tab = find.byKey(const Key('pedal_choice_group_sessions'));
      await tester.scrollUntilVisible(
        tab,
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('pedal_choice_picker')),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Scrollable &&
                    widget.axisDirection == AxisDirection.right,
              ),
            )
            .first,
      );
      await tester.tap(tab);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('pedal_choice_command:new-loop')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('pedal_choice_session:save')),
        findsOneWidget,
      );
      expect(find.text('New session'), findsOneWidget);
      expect(find.text('Save session'), findsOneWidget);

      await tester.tap(find.byKey(const Key('pedal_choice_session:save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.saveSession),
      );
    });

    testWidgets('a While held note refuses a Hold beside it, and says why', (
      tester,
    ) async {
      await pump(tester);
      await control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.track1,
          bank: 0,
          pair: const ControlGesturePair(
            press: InstrumentNoteAction(
              instrument: 'a',
              notes: [60],
              hold: InstrumentHold.held,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openCustom(tester);
      await choose(
        tester,
        field: hold,
        group: 'transport',
        choice: 'command:stop',
      );
      expect(
        find.text('Track 1: While held needs Hold set to None.'),
        findsOneWidget,
      );
      expect(tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap, isNull);
      await choose(tester, field: hold, group: 'functions', choice: 'none');
      expect(find.textContaining('While held needs'), findsNothing);
    });

    testWidgets('assigns a press from the shared catalogue', (tester) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'selected',
        choice: 'direct:mute:selected',
      );
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const TrackOperationAction(
          operation: TrackOperation.mute,
          scope: SelectedTrackScope(),
        ),
      );
    });

    testWidgets('a renamed track renames the assignment that names it', (
      tester,
    ) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'fixed',
        choice: 'direct:mute:0',
      );
      unawaited(tracks.rename(0, 'Bassline'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(press),
          matching: find.textContaining('Bassline'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a track switch carries a pair per bank', (tester) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(const Key('pedal_setup_cap_bank')));
      await tester.pumpAndSettle();
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:undo',
      );
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();

      final setup = control.state.pedalSetup;
      expect(
        setup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
      expect(
        setup.customFor(PedalButton.track1, bank: 1).press,
        const CommandAction(ControlCommand.undo),
      );
    });

    testWidgets('MODE and BANK cannot be selected for a custom assignment', (
      tester,
    ) async {
      await pump(tester);
      await openCustom(tester);
      await tester.tap(
        find.byKey(const Key('pedal_setup_cap_mode')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('pedal_setup_selected')))
            .data,
        'Track 1',
      );
    });
  });

  group('Clear custom assignments', () {
    testWidgets('clears both banks, and has nothing to clear on an empty map', (
      tester,
    ) async {
      store.values['pedal.setup'] = const PedalSetup().encode();
      await pump(tester);
      await openCustom(tester);
      const clear = Key('pedal_setup_clear_custom');
      const confirm = Key('pedal_setup_clear_confirm');
      // With nothing assigned the dialog still opens, for the default
      // map; its Clear action has nothing to do.
      await tester.tap(find.byKey(clear));
      await tester.pumpAndSettle();
      expect(
        tester.widget<LoopOutlinedButton>(find.byKey(confirm)).onTap,
        isNull,
      );
      await tester.tap(find.byKey(const Key('pedal_setup_clear_cancel')));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.hasCustomAssignments, isFalse);
      expect(find.byKey(const Key('pedal_setup_restore_custom')), findsNothing);

      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(const Key('pedal_setup_cap_bank')));
      await tester.pumpAndSettle();
      await choose(
        tester,
        field: hold,
        group: 'transport',
        choice: 'command:undo',
      );

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.custom, hasLength(2));

      await tester.tap(find.byKey(clear));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_setup_clear_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.custom, hasLength(2));

      // Only Save publishes the cleared draft across both banks.
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.hasCustomAssignments, isFalse);
      // The fixed Track controls are untouched by it.
      expect(control.state.pedalSetup.modePress, InteractionMode.mute);
      expect(control.state.pedalSetup.trackHold, TrackHold.armOverdub);
    });

    testWidgets('Restore puts the cleared assignments back into the draft', (
      tester,
    ) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('pedal_setup_restore_custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
    });

    group('Use default assignments (#1908)', () {
      const open = Key('pedal_setup_clear_custom');
      const useDefault = Key('pedal_setup_clear_default');
      const restore = Key('pedal_setup_restore_custom');
      final stored = const PedalSetup()
          .copyWith(
            modePress: InteractionMode.fx,
            trackHold: TrackHold.clearTrack,
            leds: const PedalLedMap().withColor(
              InteractionMode.record,
              PedalLedGroup.mode,
              PedalLedState.current,
              ledBlue,
            ),
          )
          .withCustom(
            PedalButton.stop,
            bank: 0,
            pair: const ControlGesturePair(
              press: CommandAction(ControlCommand.cutSound),
            ),
          );

      Future<void> openDialog(WidgetTester tester) async {
        store.values['pedal.setup'] = stored.encode();
        await pump(tester);
        await openCustom(tester);
        await tester.tap(find.byKey(open));
        await tester.pumpAndSettle();
      }

      testWidgets('replaces only the Custom map, and only on Save', (
        tester,
      ) async {
        await openDialog(tester);
        await tester.tap(find.byKey(useDefault));
        await tester.pumpAndSettle();
        expect(control.state.pedalSetup, stored);

        await tester.tap(find.byKey(save));
        await tester.pumpAndSettle();
        expect(control.state.pedalSetup, stored.withDefaultCustom());
        expect(
          PedalSetup.decode(store.values['pedal.setup']! as String),
          stored.withDefaultCustom(),
        );
      });

      testWidgets('Restore puts the earlier map back', (tester) async {
        await openDialog(tester);
        await tester.tap(find.byKey(useDefault));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(restore));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(save));
        await tester.pumpAndSettle();
        expect(control.state.pedalSetup, stored);
      });

      testWidgets('Restore after a default and then a Clear puts back the '
          'map the Clear took, the default', (tester) async {
        await openDialog(tester);
        await tester.tap(find.byKey(useDefault));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(open));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(restore));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(save));
        await tester.pumpAndSettle();
        expect(control.state.pedalSetup, stored.withDefaultCustom());
      });

      testWidgets('Cancel discards it', (tester) async {
        await openDialog(tester);
        await tester.tap(find.byKey(useDefault));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(cancel));
        await tester.pumpAndSettle();
        expect(control.state.pedalSetup, stored);
        expect(find.byKey(restore), findsNothing);
        expect(store.values['pedal.setup'], stored.encode());
      });

      testWidgets('is not offered while the map is the default', (
        tester,
      ) async {
        await pump(tester);
        await openCustom(tester);
        await tester.tap(find.byKey(open));
        await tester.pumpAndSettle();
        expect(
          tester.widget<LoopOutlinedButton>(find.byKey(useDefault)).onTap,
          isNull,
        );
        expect(
          tester
              .widget<LoopOutlinedButton>(
                find.byKey(const Key('pedal_setup_clear_confirm')),
              )
              .onTap,
          isNotNull,
        );
      });
    });

    testWidgets('Restore Custom preserves later Track controls edits', (
      tester,
    ) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_setup_context_tracks')));
      await tester.pumpAndSettle();
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await openCustom(tester);
      await tester.tap(find.byKey(const Key('pedal_setup_restore_custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();

      expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
    });

    testWidgets('Cancel in the confirmation changes nothing', (tester) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_setup_clear_cancel')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.hasCustomAssignments, isTrue);
    });
  });

  group('the picker', () {
    testWidgets('backing out changes nothing — None is a choice, and a '
        'dismissal is not it', (tester) async {
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(press));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
    });

    testWidgets('None clears the gesture', (tester) async {
      store.values['pedal.setup'] = const PedalSetup().encode();
      await pump(tester);
      await openCustom(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.hasCustomAssignments, isTrue);
      await choose(tester, field: press, group: 'functions', choice: 'none');
      expect(control.state.pedalSetup.hasCustomAssignments, isTrue);
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.hasCustomAssignments, isFalse);
    });
  });

  testWidgets('map follows published LEDs independently of edit selection', (
    tester,
  ) async {
    await pump(tester);
    final colors = List<PedalColor>.filled(10, const PedalColor(40, 160, 220));
    for (final button in PedalButton.values) {
      pedal.pushState(
        PedalStateFrame.blank().copyWith(
          pedalColors: colors,
          activeButtonMask: 1 << button.index,
        ),
      );
      await tester.pumpAndSettle();
      for (final other in PedalButton.values) {
        final cap = tester.widget<PedalSetupCap>(
          find.byKey(Key('pedal_setup_cap_${other.name}')),
        );
        expect(
          cap.ledActive,
          other == button,
          reason: '${button.name} -> ${other.name}',
        );
        expect(cap.ledColor, colors[other.index]);
      }
    }
    // Editing another pedal does not publish a command or light its LED.
    await tester.tap(find.byKey(const Key('pedal_setup_cap_track2')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PedalSetupCap>(
            find.byKey(const Key('pedal_setup_cap_track2')),
          )
          .ledActive,
      isFalse,
    );
    expect(
      tester
          .widget<PedalSetupCap>(
            find.byKey(const Key('pedal_setup_cap_track2')),
          )
          .selected,
      isTrue,
    );

    await tester.tap(find.byKey(const Key('pedal_setup_context_custom')));
    await tester.pumpAndSettle();
    pedal.pushState(PedalStateFrame.blank().copyWith(activeButtonMask: 0x3ff));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_setup_cap_bank')));
    await tester.pumpAndSettle();
    for (var i = 1; i <= 4; i++) {
      expect(
        tester
            .widget<PedalSetupCap>(find.byKey(Key('pedal_setup_cap_track$i')))
            .ledActive,
        isFalse,
        reason: 'Draft bank B is not live bank A',
      );
    }
    expect(
      tester
          .widget<PedalSetupCap>(find.byKey(const Key('pedal_setup_cap_stop')))
          .ledActive,
      isTrue,
    );
    pedal.goodbye();
    await tester.pumpAndSettle();
    for (final button in PedalButton.values) {
      expect(
        tester
            .widget<PedalSetupCap>(
              find.byKey(Key('pedal_setup_cap_${button.name}')),
            )
            .ledActive,
        isFalse,
      );
    }
  });

  testWidgets('one track selects all four hardware pedals', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_cap_track2')));
    await tester.pumpAndSettle();
    for (var i = 1; i <= 4; i++) {
      expect(
        tester
            .widget<PedalSetupCap>(find.byKey(Key('pedal_setup_cap_track$i')))
            .selected,
        isTrue,
      );
    }
  });

  testWidgets('the raised Bank cap accepts taps near its upper edge', (
    tester,
  ) async {
    var pages = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            SurfaceTheme.dark,
            routingGraphThemeFromSurface(SurfaceTheme.dark),
            SpacingTheme.standard,
            NoticeTheme.standard,
          ],
        ),
        home: Scaffold(
          body: FittedBox(
            child: PedalSetupMap(
              frame: null,
              selected: const {},
              editable: const {},
              onSelect: (_) {},
              bank: 0,
              bankSelectable: true,
              onToggleBank: () => pages++,
            ),
          ),
        ),
      ),
    );
    final cap = find.byKey(const Key('pedal_setup_cap_bank'));
    final rect = tester.getRect(cap);
    await tester.tapAt(Offset(rect.center.dx, rect.top + 8));
    await tester.pump();
    expect(pages, 1);
  });

  testWidgets('desktop picker attaches its visible scrollbar', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(hold));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('pedal_choice_picker')), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Stage closes the calling tray without saving the draft', (
    tester,
  ) async {
    var trayOpen = true;
    await pump(tester, onStage: () => trayOpen = false);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    await tester.tap(find.byKey(const Key('loop_settings_stage')));
    await tester.pumpAndSettle();
    expect(trayOpen, isFalse);
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(await settings.loadPedalSetup(), PedalSetup.fresh.encode());
  });

  testWidgets('saving built-in edits preserves a newer External save', (
    tester,
  ) async {
    await pump(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    final external = control.state.pedalSetup.external.withJack(
      PedalCtrlJack.ctrl2,
      const ExternalJackSetup(type: ExternalJackType.dualSwitch),
    );
    await control.setPedalSetup(
      control.state.pedalSetup.copyWith(external: external),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.external, external);
    expect(control.state.pedalSetup.modePress, InteractionMode.fx);
  });

  testWidgets('startup waits for the saved setup before the first edit', (
    tester,
  ) async {
    store.values['pedal.setup'] = const PedalSetup()
        .copyWith(recordHold: RecordHold.none, trackHold: TrackHold.clearTrack)
        .encode();
    store.loading = Completer<void>();
    await pump(tester, preload: false);
    expect(find.byKey(press), findsNothing);
    expect(find.byKey(save), findsNothing);
    store.loading!.complete();
    await tester.pumpAndSettle();
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.fx);
    expect(control.state.pedalSetup.recordHold, RecordHold.none);
    expect(control.state.pedalSetup.trackHold, TrackHold.clearTrack);
    final stored = PedalSetup.decode((await settings.loadPedalSetup())!);
    expect(stored.recordHold, RecordHold.none);
    expect(stored.trackHold, TrackHold.clearTrack);
  });

  testWidgets('Save waits for storage and prevents duplicate editing', (
    tester,
  ) async {
    await pump(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    store.pending = Completer<void>();
    await tester.tap(find.byKey(save));
    await tester.pump();
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);
    expect(tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap, isNull);
    expect(tester.widget<LoopOutlinedButton>(find.byKey(cancel)).onTap, isNull);
    await tester.tap(
      find.byKey(const Key('pedal_setup_cap_track1')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(
      tester
          .widget<AppText>(find.byKey(const Key('pedal_setup_selected')))
          .data,
      'MODE',
    );
    store.pending!.complete();
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.fx);
    expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
  });

  testWidgets('uncertain saved setup survives Cancel and can be confirmed', (
    tester,
  ) async {
    store.values['pedal.setup'] = const PedalSetup().encode();
    await pump(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    store.failRestore = true;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(find.byKey(const Key('pedal_setup_save_uncertain')), findsOneWidget);
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pedal_setup_save_uncertain')), findsOneWidget);
    expect(
      tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap,
      isNotNull,
    );
    store.failRestore = false;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pedal_setup_save_uncertain')), findsNothing);
    expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
    expect(
      PedalSetup.decode((await settings.loadPedalSetup())!).modePress,
      InteractionMode.mute,
    );
  });

  testWidgets('runtime-unsaved intent stays visible after Cancel and retries', (
    tester,
  ) async {
    await pump(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    control.emit(control.state.copyWith(pedalSetupRuntimeUnsaved: true));
    await tester.pump();
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetupRuntimeUnsaved, isTrue);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsOneWidget);
    expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);
    expect(
      tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap,
      isNotNull,
    );
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetupRuntimeUnsaved, isFalse);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsNothing);
    expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
  });

  testWidgets(
    'unreadable assignments need a deliberate confirmed replacement',
    (tester) async {
      const damaged = '{"trackHold":"unknown-hold"}';
      store.values['pedal.setup'] = damaged;
      await pump(tester);
      expect(control.state.pedalSetupUnavailable, isTrue);
      expect(find.byKey(const Key('pedal_setup_unavailable')), findsOneWidget);
      expect(await settings.loadPedalSetup(), damaged);

      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_setup_unavailable')), findsOneWidget);
      expect(await settings.loadPedalSetup(), damaged);
      expect(
        tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap,
        isNotNull,
      );

      store.refuse = true;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetupUnavailable, isTrue);
      expect(await settings.loadPedalSetup(), damaged);
      expect(find.byKey(const Key('pedal_setup_unavailable')), findsOneWidget);
      expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);

      store.refuse = false;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetupUnavailable, isFalse);
      expect(find.byKey(const Key('pedal_setup_unavailable')), findsNothing);
      expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
      expect(await settings.loadPedalSetup(), const PedalSetup().encode());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Custom recovery warning leaves header actions reachable', (
    tester,
  ) async {
    await pump(tester);
    await openCustom(tester);
    await choose(
      tester,
      field: press,
      group: 'transport',
      choice: 'command:stop',
    );
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
    await tester.pumpAndSettle();
    store.failRestore = true;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();

    final warning = tester.getRect(
      find.byKey(const Key('pedal_setup_save_uncertain')),
    );
    final actions = [
      const Key('pedal_setup_clear_custom'),
      const Key('pedal_setup_restore_custom'),
      cancel,
      save,
    ];
    for (final key in actions) {
      final button = find.byKey(key);
      final rect = tester.getRect(button);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(1920));
      expect(rect.bottom, lessThan(warning.top));
      expect(button.hitTestable(), findsOneWidget);
    }
    for (final button in PedalButton.values) {
      final cap = find.byKey(Key('pedal_setup_cap_${button.name}'));
      if (cap.evaluate().isNotEmpty) {
        expect(warning.overlaps(tester.getRect(cap)), isFalse);
      }
    }
    expect(tester.takeException(), isNull);
    expect(control.state.pedalSetup.hasCustomAssignments, isTrue);

    store.failRestore = false;
    await tester.tap(find.byKey(const Key('pedal_setup_restore_custom')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pedal_setup_save_uncertain')), findsNothing);
    expect(control.state.pedalSetup.hasCustomAssignments, isTrue);
  });

  testWidgets('failed Save retains live setup and draft for retry', (
    tester,
  ) async {
    await pump(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    store.refuse = true;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(await settings.loadPedalSetup(), PedalSetup.fresh.encode());
    expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsOneWidget);
    expect(
      tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap,
      isNotNull,
    );
    store.refuse = false;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.fx);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsNothing);
    expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
  });
  Future<void> openLeds(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('pedal_setup_context_leds')));
    await tester.pumpAndSettle();
  }

  Future<void> ledMode(WidgetTester tester, InteractionMode mode) async {
    await tester.tap(find.byKey(Key('pedal_led_mode_${mode.name}')));
    await tester.pumpAndSettle();
  }

  bool modeTabSelected(WidgetTester tester, InteractionMode mode) => tester
      .widget<LoopChoiceButton>(find.byKey(Key('pedal_led_mode_${mode.name}')))
      .selected;

  /// Opens the colour editor from [field] and commits it at zero brightness.
  Future<void> paintBlack(WidgetTester tester, Key field) async {
    await tester.tap(find.byKey(field));
    await tester.pumpAndSettle();
    tester
        .widget<LoopSlider>(
          find.byKey(const Key('pedal_color_slider_brightness')),
        )
        .onChanged(0);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_color_done')));
    await tester.pumpAndSettle();
  }

  const black = PedalColor(0, 0, 0);
  PedalSetupCap capOf(WidgetTester tester, PedalButton button) => tester
      .widget<PedalSetupCap>(find.byKey(Key('pedal_setup_cap_${button.name}')));

  group('LED colors', () {
    testWidgets(
      'Record opens with every group editable; the track pedals edit as one',
      (tester) async {
        await pump(tester);
        await openLeds(tester);
        final l10n = AppLocalizations.of(
          tester.element(find.byType(PedalSetupPage)),
        );
        for (final button in PedalButton.values) {
          expect(capOf(tester, button).enabled, isTrue, reason: button.name);
          // The map previews the mode's colours, lit.
          expect(capOf(tester, button).ledActive, isTrue, reason: button.name);
        }
        expect(capOf(tester, PedalButton.mode).ledColor, ledRed);
        expect(capOf(tester, PedalButton.bank).ledColor, ledBankB);
        await tester.tap(find.byKey(const Key('pedal_setup_cap_track3')));
        await tester.pumpAndSettle();
        for (final button in kTrackSwitches) {
          expect(capOf(tester, button).selected, isTrue, reason: button.name);
        }
        expect(find.text(l10n.pedalSetupTrackGroup), findsOneWidget);
        for (final state in [
          PedalLedState.recording,
          PedalLedState.overdubbing,
          PedalLedState.playing,
          PedalLedState.selected,
          PedalLedState.pressed,
        ]) {
          expect(
            find.byKey(Key('pedal_led_state_${state.name}')),
            findsOneWidget,
            reason: state.name,
          );
        }
        // The colour wells sit a spacing token apart (#1590 PED-3).
        expect(
          tester
                  .getTopLeft(
                    find.byKey(const Key('pedal_led_state_overdubbing')),
                  )
                  .dx -
              tester
                  .getTopRight(
                    find.byKey(const Key('pedal_led_state_recording')),
                  )
                  .dx,
          SpacingTheme.standard.xl,
        );
        for (final key in [
          for (final mode in InteractionMode.values)
            'pedal_led_mode_${mode.name}',
          'pedal_setup_context_tracks',
          'pedal_setup_context_custom',
          'pedal_setup_context_leds',
        ]) {
          final rect = tester.getRect(find.byKey(Key(key)));
          for (final button in PedalButton.values) {
            final cap = tester.getRect(
              find.byKey(Key('pedal_setup_cap_${button.name}')),
            );
            expect(rect.overlaps(cap), isFalse, reason: '$key $button');
          }
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('the mode tabs switch the shown colour map, and only LED '
        'colors shows them', (tester) async {
      await pump(tester);
      final record = find.byKey(const Key('pedal_led_mode_record'));
      expect(record, findsNothing);
      await tester.tap(find.byKey(const Key('pedal_setup_context_custom')));
      await tester.pumpAndSettle();
      expect(record, findsNothing);
      await openLeds(tester);
      expect(record, findsOneWidget);
      await ledMode(tester, InteractionMode.mute);
      expect(capOf(tester, PedalButton.mode).ledColor, ledGreen);
      expect(capOf(tester, PedalButton.track1).ledColor, ledGreen);
      expect(find.byKey(const Key('pedal_led_state_armed')), findsOneWidget);
      // Custom colours only MODE and Bank; its pedals carry their own colour
      // beside their assignment.
      await ledMode(tester, InteractionMode.custom);
      for (final button in PedalButton.values) {
        final own = PedalBindingKey.unbindable.contains(button);
        expect(capOf(tester, button).enabled, own, reason: button.name);
        expect(capOf(tester, button).ledActive, own, reason: button.name);
      }
      expect(capOf(tester, PedalButton.mode).selected, isTrue);
      expect(capOf(tester, PedalButton.mode).ledColor, ledYellow);
      expect(find.byKey(const Key('pedal_led_state_current')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Record and Mute are separate modes, each named and with its own map',
      (tester) async {
        await pump(tester);
        await openLeds(tester);
        final l10n = AppLocalizations.of(
          tester.element(find.byType(PedalSetupPage)),
        );
        // One tab per mode, each by its own name, never the Exit action,
        // across the content box under the title row.
        final content = tester.getRect(
          find.byKey(const Key('pedal_setup_page')),
        );
        Rect? previous;
        for (final mode in InteractionMode.values) {
          final tab = find.byKey(Key('pedal_led_mode_${mode.name}'));
          expect(
            tester.widget<LoopChoiceButton>(tab).label,
            pedalLedModeLabel(l10n, mode),
          );
          final rect = tester.getRect(tab);
          expect(rect.height, 64, reason: mode.name);
          if (previous != null) {
            expect(rect.top, previous.top, reason: mode.name);
            expect(
              rect.left - previous.right,
              moreOrLessEquals(SpacingTheme.standard.sm),
              reason: mode.name,
            );
          }
          previous = rect;
        }
        expect(
          tester.getRect(find.byKey(const Key('pedal_led_mode_record'))).left,
          content.left + SpacingTheme.standard.xxl,
        );
        expect(
          previous!.right,
          moreOrLessEquals(content.right - SpacingTheme.standard.xxl),
        );
        expect(find.text(l10n.actionModeExit), findsNothing);
        expect(modeTabSelected(tester, InteractionMode.record), isTrue);
        await ledMode(tester, InteractionMode.mute);
        expect(modeTabSelected(tester, InteractionMode.mute), isTrue);
        expect(modeTabSelected(tester, InteractionMode.record), isFalse);

        await paintBlack(tester, const Key('pedal_led_state_armed'));
        await tester.tap(find.byKey(save));
        await tester.pumpAndSettle();
        final leds = control.state.pedalSetup.leds;
        expect(
          leds.colorFor(
            InteractionMode.mute,
            PedalLedGroup.tracks,
            PedalLedState.armed,
          ),
          black,
        );
        expect(leds.isEdited(InteractionMode.record), isFalse);
        // The console lights from the active mode's map: a dark track pedal
        // carries its group's first colour, Mute's armed or Record's
        // recording.
        control.setMode(InteractionMode.mute);
        await tester.pumpAndSettle();
        expect(pedal.lastFrame!.colorFor(PedalButton.track2), black);
        control.setMode(InteractionMode.record);
        await tester.pumpAndSettle();
        expect(pedal.lastFrame!.colorFor(PedalButton.track2), ledRed);
      },
    );

    testWidgets("opens on the console's mode", (tester) async {
      await pump(tester, mode: InteractionMode.mute);
      await openLeds(tester);
      expect(modeTabSelected(tester, InteractionMode.mute), isTrue);
      expect(find.byKey(const Key('pedal_led_state_armed')), findsOneWidget);
    });

    testWidgets(
      'a state colour previews in the draft, then saves, persists and lights',
      (tester) async {
        await pump(tester);
        await openLeds(tester);
        await tester.tap(find.byKey(const Key('pedal_setup_cap_mode')));
        await tester.pumpAndSettle();
        await paintBlack(tester, const Key('pedal_led_state_current'));
        expect(capOf(tester, PedalButton.mode).ledColor, black);
        // Nothing reaches the rig before Save.
        expect(pedal.lastFrame!.colorFor(PedalButton.mode), ledRed);
        expect(control.state.pedalSetup.leds.isEmpty, isTrue);
        await tester.tap(find.byKey(cancel));
        await tester.pumpAndSettle();
        expect(capOf(tester, PedalButton.mode).ledColor, ledRed);

        await paintBlack(tester, const Key('pedal_led_state_current'));
        await tester.tap(find.byKey(save));
        await tester.pumpAndSettle();
        expect(
          control.state.pedalSetup.leds.colorFor(
            InteractionMode.record,
            PedalLedGroup.mode,
            PedalLedState.current,
          ),
          black,
        );
        expect(pedal.lastFrame!.colorFor(PedalButton.mode), black);
        final loaded = PedalSetup.decode((await settings.loadPedalSetup())!);
        expect(loaded, control.state.pedalSetup);
        // Another mode is untouched.
        control.setMode(InteractionMode.mute);
        await tester.pumpAndSettle();
        expect(pedal.lastFrame!.colorFor(PedalButton.mode), ledGreen);
      },
    );

    testWidgets('reset to defaults puts the shown mode back', (tester) async {
      await pump(tester);
      await openLeds(tester);
      final reset = find.byKey(const Key('pedal_led_reset'));
      expect(tester.widget<LoopOutlinedButton>(reset).onTap, isNull);
      await paintBlack(tester, const Key('pedal_led_state_playing'));
      await ledMode(tester, InteractionMode.fx);
      await paintBlack(tester, const Key('pedal_led_state_engaged'));
      expect(tester.widget<LoopOutlinedButton>(reset).onTap, isNotNull);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(tester.widget<LoopOutlinedButton>(reset).onTap, isNull);
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      final leds = control.state.pedalSetup.leds;
      expect(leds.isEdited(InteractionMode.fx), isFalse);
      expect(
        leds.colorFor(
          InteractionMode.record,
          PedalLedGroup.tracks,
          PedalLedState.playing,
        ),
        black,
      );
    });

    testWidgets(
      'cancel color and changed live setup cannot resurrect a stale dialog',
      (tester) async {
        await pump(tester);
        await openLeds(tester);
        await tester.tap(find.byKey(const Key('pedal_led_state_recording')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pedal_color_cancel')));
        await tester.pumpAndSettle();
        expect(
          tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap,
          isNull,
        );
        await tester.tap(find.byKey(const Key('pedal_led_state_recording')));
        await tester.pumpAndSettle();
        final replacement = control.state.pedalSetup.copyWith(
          modePress: InteractionMode.fx,
        );
        await control.setPedalSetup(replacement);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pedal_color_done')));
        await tester.pumpAndSettle();
        expect(control.state.pedalSetup, replacement);
        expect(
          tester.widget<LoopOutlinedButton>(find.byKey(save)).onTap,
          isNull,
        );
      },
    );

    testWidgets('failed colour Save keeps the wire colour and retries', (
      tester,
    ) async {
      await pump(tester);
      await openLeds(tester);
      await tester.tap(find.byKey(const Key('pedal_setup_cap_mode')));
      await tester.pumpAndSettle();
      await paintBlack(tester, const Key('pedal_led_state_current'));
      store.refuse = true;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_setup_save_failed')), findsOneWidget);
      expect(control.state.pedalSetup.leds.isEmpty, isTrue);
      expect(pedal.lastFrame!.colorFor(PedalButton.mode), ledRed);
      expect(capOf(tester, PedalButton.mode).ledColor, black);
      store.refuse = false;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(pedal.lastFrame!.colorFor(PedalButton.mode), black);
    });

    testWidgets(
      'Custom controls colour each assignment beside its mapping, per bank',
      (tester) async {
        await pump(tester);
        await tester.tap(find.byKey(const Key('pedal_setup_context_custom')));
        await tester.pumpAndSettle();
        // Track 1, bank A.
        await paintBlack(tester, const Key('pedal_setup_color_lit'));
        await tester.tap(find.byKey(const Key('pedal_setup_cap_stop')));
        await tester.pumpAndSettle();
        await paintBlack(tester, const Key('pedal_setup_color_pressed'));
        await tester.tap(find.byKey(save));
        await tester.pumpAndSettle();
        final leds = control.state.pedalSetup.leds;
        expect(
          leds.customColorFor(
            const PedalBindingKey(button: PedalButton.track1, bank: 0),
            PedalLedState.lit,
          ),
          black,
        );
        expect(
          leds.customColorFor(
            const PedalBindingKey(button: PedalButton.track1, bank: 1),
            PedalLedState.lit,
          ),
          ledWhite,
        );
        expect(
          leds.customColorFor(
            const PedalBindingKey(button: PedalButton.stop),
            PedalLedState.pressed,
          ),
          black,
        );
        // Custom mode carries Track 1's own colour onto the wire.
        control.setMode(InteractionMode.custom);
        await tester.pumpAndSettle();
        expect(pedal.lastFrame!.colorFor(PedalButton.track1), black);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
