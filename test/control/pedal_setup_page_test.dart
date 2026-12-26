import 'dart:async';

import 'package:controller_repository/controller_repository.dart';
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
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/pedal_color_display.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/custom_setup/custom_setup_page.dart';
import 'package:segno/control/view/external_pedals/external_pedals_page.dart';
import 'package:segno/control/view/pedal_colours/pedal_colours_page.dart';
import 'package:segno/control/view/pedal_lights/pedal_lights_page.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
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
import '../helpers/standard_palettes.dart';
import '../helpers/test_fade_settings.dart';
import '../helpers/test_log.dart';
import '../helpers/test_mix_settings.dart';
import '../helpers/text_fit.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

class _ControlledStore extends FakeKeyValueStore {
  Completer<void>? pending;

  /// Refuses a new setup. Writing back the stored one, which is how the
  /// repository restores its checkpoint after a refusal, still succeeds.
  bool refuse = false;
  bool failRestore = false;
  int failedWrites = 0;
  int setupWrites = 0;
  bool refuseHoldTime = false;
  Completer<void>? loading;

  @override
  Future<String?> getString(String key) async {
    if (key == 'pedal.setup') await loading?.future;
    return await super.getString(key);
  }

  @override
  Future<void> setInt(String key, int value) async {
    if (refuseHoldTime && key == 'pedal.long_press_ms') {
      throw Exception('storage unavailable');
    }
    await super.setInt(key, value);
  }

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'pedal.setup') {
      setupWrites++;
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

/// The Pedals screen keeps changes local until storage confirms Save.
void main() {
  // The sheets are measured in the faces the console draws.
  setUpAll(loadBundledFonts);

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
    when(() => looper.bounceRevision).thenReturn(0);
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
    InteractionMode mode = InteractionMode.record,
    PedalLink? link,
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
    pedal = PedalRepository(link ?? NoopPedalLink());
    final pedalCubit = PedalCubit(pedal: pedal);
    addTearDown(() => unawaited(pedalCubit.close()));
    final controller = ControllerRepository(
      sources: [ConsoleCtrlSource(pedal)],
    );
    addTearDown(() => unawaited(controller.dispose()));
    final ownedFade = testFadeSettings();
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: FxChainPersistence(looper: looper),
      looper: looper,
      mixSettings: mixSettings,
      pedal: pedal,
      controller: controller,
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

    resetSegnoNavigatorForTest();
    // Above the navigator, as the app has them, so a page Pedals opens
    // reads them too.
    await tester.pumpWidget(
      RepositoryProvider<LooperRepository>.value(
        value: looper,
        child: MultiBlocProvider(
          providers: [
            BlocProvider.value(value: control),
            BlocProvider.value(value: pedalCubit),
            BlocProvider.value(value: tracks),
          ],
          child: MaterialApp(
            navigatorKey: segnoNavigatorKey,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: SurfaceTheme.displayFont,
              extensions: [
                ...standardPalettes,
                SurfaceTheme.dark,
                routingGraphThemeFromSurface(SurfaceTheme.dark),
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: const PedalSetupPage(),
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

  const press = Key('pedal_setup_press');
  const hold = Key('pedal_setup_hold');

  /// Opens the chooser of the gesture [field] names, on Custom setup.
  Future<void> openDetail(WidgetTester tester, Key field) async {
    await tester.tap(
      find.byKey(Key('custom_detail_${field == hold ? 'hold' : 'press'}')),
    );
    await tester.pumpAndSettle();
  }

  /// Opens [field] and picks [choice] from [group]. A Custom row opens Custom
  /// setup, where the same gesture is picked and saved.
  Future<void> choose(
    WidgetTester tester, {
    required Key field,
    required String group,
    required String choice,
  }) async {
    await tester.tap(find.byKey(field));
    await tester.pumpAndSettle();
    final custom = find.byKey(const Key('custom_save')).evaluate().isNotEmpty;
    if (custom) await openDetail(tester, field);
    final tab = find.byKey(Key('pedal_choice_group_$group'));
    if (tab.evaluate().isNotEmpty) {
      await tester.tap(tab);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(Key('pedal_choice_$choice')));
    await tester.pumpAndSettle();
    if (!custom) return;
    await tester.tap(find.byKey(const Key('custom_save')));
    await tester.pumpAndSettle();
  }

  const save = Key('pedal_setup_save');
  const cancel = Key('pedal_setup_cancel');

  String? selectedName(WidgetTester tester) => tester
      .widget<Text>(
        find
            .descendant(
              of: find.byKey(const Key('pedal_setup_selected')),
              matching: find.byType(Text),
            )
            .first,
      )
      .data;

  bool capSelected(WidgetTester tester, PedalButton button) => tester
      .widget<Semantics>(
        find
            .ancestor(
              of: find.byKey(Key('pedal_setup_cap_${button.name}')),
              matching: find.byType(Semantics),
            )
            .first,
      )
      .properties
      .selected!;

  Future<void> tapCap(WidgetTester tester, PedalButton button) async {
    await tester.tap(find.byKey(Key('pedal_setup_cap_${button.name}')));
    await tester.pumpAndSettle();
  }

  Future<void> selectMode(WidgetTester tester) =>
      tapCap(tester, PedalButton.mode);

  const recordMute = Key('pedal_setup_record_mute');
  const bankRow = Key('pedal_setup_bank_row');

  group('the SetupPedals board', () {
    testWidgets('Pedal colours names the chosen colours and opens them', (
      tester,
    ) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      final row = find.byKey(const Key('pedal_setup_colours'));
      expect(
        tester.widget<SetupLinkRow>(row).value,
        l10n.appearancePedalColoursOnePerPedal,
      );
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(PedalColoursPage), findsOneWidget);
    });

    testWidgets('Pedal lights shows the chosen lights and opens them', (
      tester,
    ) async {
      await pump(tester);
      Color? bar() {
        final decoration = tester
            .widget<Container>(
              find.descendant(
                of: find.byKey(const Key('pedal_setup_light_playing')),
                matching: find.byType(Container),
              ),
            )
            .decoration;
        return (decoration! as BoxDecoration).color;
      }

      expect(bar(), pedalColorDisplay(0, 255, 0));
      // An unsaved draft does not hide a light chosen since.
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await tester.tap(find.byKey(const Key('pedal_setup_lights')));
      await tester.pumpAndSettle();
      expect(find.byType(PedalLightsPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('pedal_lights_playing')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_lights_swatch_1')));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.leds.of(PedalLight.playing), ledRed);
      await tester.tap(find.byKey(const Key('pedal_page_back')));
      await tester.pumpAndSettle();
      expect(bar(), pedalColorDisplay(255, 0, 0));
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      expect(control.state.pedalSetup.leds.of(PedalLight.playing), ledRed);
    });

    testWidgets('the pedal board, the selected pedal, Pedal lights and '
        'External pedals', (tester) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(find.text(l10n.setupPedalsBoardTitle), findsOne);
      expect(find.text(l10n.setupPedalsLightsTitle), findsOne);
      expect(find.text(l10n.setupPedalsHoldTimeTitle), findsOne);
      expect(find.text(l10n.setupPedalsExternalTitle), findsOne);
      expect(find.byKey(const Key('pedal_setup_lights')), findsOne);
      expect(find.byKey(const Key('pedal_setup_jack_ctrl1')), findsOne);
      expect(find.byKey(const Key('pedal_setup_jack_ctrl2')), findsOne);
      // No pedal board is talking in this harness.
      expect(find.text(l10n.setupPedalsNotConnected), findsOne);
      // The drawing's pedals sit where the board draws them.
      final recPlay = tester.getTopLeft(
        find.byKey(const Key('pedal_setup_cap_recPlay')),
      );
      expect(recPlay.dx, 78 - 8);
      expect(recPlay.dy, closeTo(552.8 - 26, 0.5));
    });

    testWidgets('opens on Track 1: its hold in Tracks and its Custom '
        'pair', (tester) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(selectedName(tester), l10n.setupPedalsTitleTrack(1));
      expect(find.text(l10n.setupPedalsTrackHelp('A')), findsOne);
      expect(find.byKey(press), findsOne);
      expect(find.byKey(hold), findsOne);
      expect(
        find.descendant(
          of: find.byKey(recordMute),
          matching: find.text(l10n.actionArmOverdub),
        ),
        findsOne,
      );
      expect(find.text(l10n.setupPedalsTrackHoldSub), findsOne);
    });

    testWidgets('every pedal is selected on the board and shows its own '
        'block', (tester) async {
      await pump(tester);
      for (final button in PedalButton.values) {
        await tapCap(tester, button);
        final reason = button.name;
        expect(capSelected(tester, button), isTrue, reason: reason);
        final ownHold =
            kTrackSwitches.contains(button) || button == PedalButton.recPlay;
        expect(
          find.byKey(press),
          button == PedalButton.bank ? findsNothing : findsOne,
          reason: reason,
        );
        expect(
          find.byKey(recordMute),
          ownHold ? findsOne : findsNothing,
          reason: reason,
        );
        expect(
          find.byKey(bankRow),
          button == PedalButton.bank ? findsOne : findsNothing,
          reason: reason,
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('MODE shows the modes its press and its hold enter in '
        'Tracks, and says where the others exit to', (tester) async {
      await pump(tester);
      await selectMode(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(selectedName(tester), l10n.setupPedalsTitleMode);
      // The accepted default keeps short Mute and held Custom separate.
      expect(find.text(l10n.actionModeMute), findsOneWidget);
      expect(find.text(l10n.actionModeCustom), findsOneWidget);
      expect(find.text(l10n.setupPedalsModeHelp), findsOneWidget);
    });

    testWidgets('STOP, UNDO and CLEAR keep their job in Tracks', (
      tester,
    ) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      for (final button in [
        PedalButton.stop,
        PedalButton.undo,
        PedalButton.clear,
      ]) {
        await tapCap(tester, button);
        expect(
          find.text(l10n.setupPedalsCustomHelp),
          findsOne,
          reason: button.name,
        );
        expect(find.byKey(recordMute), findsNothing, reason: button.name);
      }
    });

    testWidgets('BANK tapped a second time shows bank B, and so does its '
        'row', (tester) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      await tapCap(tester, PedalButton.bank);
      expect(find.text(l10n.pedalSetupBankNote), findsOneWidget);
      expect(find.text(l10n.setupPedalsBankValue('A')), findsOne);

      await tapCap(tester, PedalButton.bank);
      expect(find.text(l10n.setupPedalsBankValue('B')), findsOne);
      await tapCap(tester, PedalButton.track1);
      expect(selectedName(tester), l10n.setupPedalsTitleTrack(5));
      expect(find.text(l10n.setupPedalsTrackHelp('B')), findsOne);

      // Selecting BANK from another pedal does not change the bank.
      await tapCap(tester, PedalButton.bank);
      expect(find.text(l10n.setupPedalsBankValue('B')), findsOne);
      await tester.tap(find.byKey(bankRow));
      await tester.pumpAndSettle();
      expect(find.text(l10n.setupPedalsBankValue('A')), findsOne);
    });

    testWidgets('only the tapped track pedal is selected', (tester) async {
      await pump(tester);
      await tapCap(tester, PedalButton.track2);
      for (final button in kTrackSwitches) {
        expect(
          capSelected(tester, button),
          button == PedalButton.track2,
          reason: button.name,
        );
      }
    });

    testWidgets('a CTRL jack opens External pedals on it, and Back returns', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('pedal_setup_jack_ctrl2')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExternalPedalsPage>(find.byType(ExternalPedalsPage))
            .focus,
        PedalCtrlJack.ctrl2,
      );
      await tester.tap(find.byKey(const Key('ext_cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_setup_page')), findsOne);
    });

    testWidgets("MODE's Custom setup row opens Custom setup, and so does a "
        "pedal's Custom row, on that pedal and bank", (tester) async {
      await pump(tester);
      await selectMode(tester);
      await tester.tap(find.byKey(const Key('pedal_setup_custom')));
      await tester.pumpAndSettle();
      expect(find.byType(CustomSetupPage), findsOne);
      await tester.tap(find.byKey(const Key('custom_cancel')));
      await tester.pumpAndSettle();

      await tapCap(tester, PedalButton.bank);
      await tapCap(tester, PedalButton.bank);
      await tapCap(tester, PedalButton.track3);
      await tester.tap(find.byKey(press));
      await tester.pumpAndSettle();
      expect(find.text('Track 3 · Bank B'), findsOne);
    });

    group('leaving with unsaved changes asks first (SEG-244)', () {
      const sheet = Key('leave_sheet');

      Future<void> tap(WidgetTester tester, String key) async {
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
      }

      /// Opens Pedals over another page, as Setup does.
      Future<void> open(WidgetTester tester) async {
        await pump(tester);
        segnoNavigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const PedalSetupPage(key: Key('opened')),
          ),
        );
        await tester.pumpAndSettle();
        await selectMode(tester);
      }

      final opened = find.byKey(const Key('opened'));

      testWidgets('nothing changed leaves at once', (tester) async {
        await open(tester);
        await tap(tester, 'setup_leading');
        expect(find.byKey(sheet), findsNothing);
        expect(opened, findsNothing);
      });

      testWidgets("Pedals: Cancel stays, Don't save drops it", (tester) async {
        await open(tester);
        await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
        await tap(tester, 'setup_leading');
        expect(find.byKey(sheet), findsOneWidget);
        await tap(tester, 'leave_cancel');
        expect(opened, findsOneWidget);
        await tap(tester, 'setup_leading');
        await tap(tester, 'leave_discard');
        expect(opened, findsNothing);
        expect(control.state.pedalSetup.modePress, InteractionMode.mute);
      });

      testWidgets('Pedals: Save saves and leaves', (tester) async {
        await open(tester);
        await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
        await tap(tester, 'setup_leading');
        await tap(tester, 'leave_save');
        expect(opened, findsNothing);
        expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      });

      testWidgets('External pedals: Save saves and leaves', (tester) async {
        await open(tester);
        await tap(tester, 'pedal_setup_jack_ctrl1');
        await tap(tester, 'ext_type_ctrl1_dualSwitch');
        await tap(tester, 'board_header_leading');
        expect(find.byKey(sheet), findsOneWidget);
        await tap(tester, 'leave_save');
        expect(find.byType(ExternalPedalsPage), findsNothing);
        expect(
          control.state.pedalSetup.external.forJack(PedalCtrlJack.ctrl1).type,
          ExternalJackType.dualSwitch,
        );
      });

      testWidgets("Custom: Don't save drops it, and a Clear waiting on Pedals "
          'is not asked about', (tester) async {
        await open(tester);
        await tap(tester, 'pedal_setup_clear_custom');
        await tap(tester, 'pedal_setup_clear_confirm');
        await tap(tester, 'pedal_setup_custom');
        await tap(tester, 'board_header_leading');
        expect(find.byKey(sheet), findsNothing);
        expect(find.byType(CustomSetupPage), findsNothing);

        await tapCap(tester, PedalButton.track1);
        await tap(tester, 'pedal_setup_press');
        await openDetail(tester, press);
        await tap(tester, 'pedal_choice_group_transport');
        await tap(tester, 'pedal_choice_command:stop');
        final before = control.state.pedalSetup;
        await tap(tester, 'board_header_leading');
        await tap(tester, 'leave_discard');
        expect(find.byType(CustomSetupPage), findsNothing);
        expect(control.state.pedalSetup, before);
      });
    });

    testWidgets('an unsaved draft and the External pedals Save leave each '
        'other alone', (tester) async {
      await pump(tester);
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await tester.tap(find.byKey(const Key('pedal_setup_jack_ctrl1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_type_ctrl1_dualSwitch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      ExternalJackType type() =>
          control.state.pedalSetup.external.forJack(PedalCtrlJack.ctrl1).type;
      // The jack is saved; the draft is not, and is still there.
      expect(type(), ExternalJackType.dualSwitch);
      expect(control.state.pedalSetup.modePress, InteractionMode.mute);

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      expect(type(), ExternalJackType.dualSwitch);
    });

    testWidgets('an unsaved draft and the Custom setup Save leave each other '
        'alone', (tester) async {
      await pump(tester);
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await tapCap(tester, PedalButton.track1);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      ControlAction? custom() =>
          control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press;
      expect(custom(), const CommandAction(ControlCommand.stop));
      expect(control.state.pedalSetup.modePress, InteractionMode.mute);

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      expect(custom(), const CommandAction(ControlCommand.stop));
    });

    testWidgets('Custom setup starts from a Clear not saved yet, and what it '
        'saves is not cleared again', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SetupMorphButton>(find.byKey(save)).onTap,
        isNotNull,
      );
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      expect(control.state.pedalSetup.custom, hasLength(1));
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
      // Nothing is left to save or to restore.
      expect(tester.widget<SetupMorphButton>(find.byKey(save)).onTap, isNull);
      expect(find.byKey(const Key('pedal_setup_restore_custom')), findsNothing);
    });

    testWidgets("MODE's press: Save applies the draft through the cubit "
        'and persists it', (tester) async {
      await pump(tester);
      await selectMode(tester);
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

    Finder holdTime(PedalHoldTime time) =>
        find.byKey(Key('pedal_setup_hold_time_${time.name}'));
    bool holdTimeSelected(WidgetTester tester, PedalHoldTime time) =>
        tester.widget<SetupOption>(holdTime(time)).selected ?? false;

    testWidgets('Hold time offers 0.5, 0.8 and 1.2 s, and Save keeps the one '
        'chosen (SEG-173)', (tester) async {
      await pump(tester);
      for (final label in ['0.5 s', '0.8 s', '1.2 s']) {
        expect(find.text(label), findsOne);
      }
      expect(holdTimeSelected(tester, PedalHoldTime.medium), isTrue);

      await tester.tap(holdTime(PedalHoldTime.long));
      await tester.pumpAndSettle();
      expect(holdTimeSelected(tester, PedalHoldTime.long), isTrue);
      expect(control.state.holdTime, PedalHoldTime.medium);

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.holdTime, PedalHoldTime.long);
      expect(await settings.loadPedalHoldTime(), PedalHoldTime.long);
      expect(holdTimeSelected(tester, PedalHoldTime.long), isTrue);
    });

    testWidgets('Cancel puts the saved Hold time back (SEG-173)', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(holdTime(PedalHoldTime.short));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
      expect(holdTimeSelected(tester, PedalHoldTime.medium), isTrue);
      expect(await settings.loadPedalHoldTime(), PedalHoldTime.medium);
    });

    testWidgets('a refused Hold time stays in the draft, and choosing the '
        'saved one again clears the message (SEG-173)', (tester) async {
      await pump(tester);
      store.refuseHoldTime = true;
      await tester.tap(holdTime(PedalHoldTime.long));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      const failed = Key('pedal_setup_save_failed');
      expect(find.byKey(failed), findsOne);
      expect(holdTimeSelected(tester, PedalHoldTime.long), isTrue);
      expect(control.state.holdTime, PedalHoldTime.medium);

      await tester.tap(holdTime(PedalHoldTime.medium));
      await tester.pumpAndSettle();
      expect(find.byKey(failed), findsNothing);
    });

    testWidgets('when only the Hold time is refused, the message says so and '
        'the rest is saved (SEG-173)', (tester) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      store.refuseHoldTime = true;
      await tester.tap(holdTime(PedalHoldTime.long));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(find.text(l10n.setupPedalsHoldTimeSaveFailed), findsOne);
      expect(control.state.pedalSetup.modePress, InteractionMode.fx);
      expect(control.state.holdTime, PedalHoldTime.medium);
    });

    testWidgets('a refused setup leaves the Hold time as it was (SEG-173)', (
      tester,
    ) async {
      await pump(tester);
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await tester.tap(holdTime(PedalHoldTime.short));
      await tester.pumpAndSettle();
      store.refuse = true;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.holdTime, PedalHoldTime.medium);
      expect(await settings.loadPedalHoldTime(), PedalHoldTime.medium);

      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
      expect(holdTimeSelected(tester, PedalHoldTime.medium), isTrue);
    });

    testWidgets('a Hold time alone does not replace a setup that cannot be '
        'read (SEG-173)', (tester) async {
      store.values['pedal.setup'] = '{"trackHold":"unknown-hold"}';
      await pump(tester);
      await tester.tap(holdTime(PedalHoldTime.long));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.holdTime, PedalHoldTime.long);
      expect(store.values['pedal.setup'], '{"trackHold":"unknown-hold"}');
    });

    testWidgets("MODE's hold changes the draft, and Cancel discards it", (
      tester,
    ) async {
      await pump(tester);
      await selectMode(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      await choose(tester, field: hold, group: 'modes', choice: 'none');
      expect(find.text(l10n.actionModeCustom), findsNothing);
      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.modeHold, InteractionMode.custom);
      expect(find.text(l10n.actionModeCustom), findsOneWidget);
    });

    testWidgets('the Record and Mute field on a track pedal sets the hold '
        'of all four', (tester) async {
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(control.state.pedalSetup.trackHold, TrackHold.armOverdub);
      await choose(
        tester,
        field: recordMute,
        group: 'track_hold',
        choice: 'track_hold_clearTrack',
      );
      expect(control.state.pedalSetup.trackHold, TrackHold.armOverdub);
      // Every track pedal shows the one setting.
      await tapCap(tester, PedalButton.track3);
      expect(
        find.descendant(
          of: find.byKey(recordMute),
          matching: find.text(l10n.actionClearTrack),
        ),
        findsOne,
      );
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.trackHold, TrackHold.clearTrack);
    });

    testWidgets('the Record and Mute field on REC / PLAY sets its hold', (
      tester,
    ) async {
      await pump(tester);
      await tapCap(tester, PedalButton.recPlay);
      final before = control.state.pedalSetup.recordHold;
      final next = RecordHold.values.firstWhere((hold) => hold != before);
      await choose(
        tester,
        field: recordMute,
        group: 'record_hold',
        choice: 'record_hold_${next.name}',
      );
      expect(control.state.pedalSetup.recordHold, before);
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetup.recordHold, next);
    });

    testWidgets('one Save sends one setup with every edit in it', (
      tester,
    ) async {
      await pump(tester);
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await choose(
        tester,
        field: recordMute,
        group: 'track_hold',
        choice: 'track_hold_none',
      );
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      final writes = store.setupWrites;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();

      expect(store.setupWrites, writes + 1);
      final setup = control.state.pedalSetup;
      expect(
        setup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
      expect(setup.trackHold, TrackHold.none);
      expect(setup.modePress, InteractionMode.fx);
      expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
    });

    testWidgets('Save and Cancel are inert until something is edited', (
      tester,
    ) async {
      await pump(tester);
      expect(tester.widget<SetupMorphButton>(find.byKey(save)).onTap, isNull);
      expect(tester.widget<SetupButton>(find.byKey(cancel)).onTap, isNull);
    });
  });

  group('Custom assignments', () {
    testWidgets('the Sessions tab offers New session and Save session, and one '
        'is assigned from it (#1910)', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(press));
      await tester.pumpAndSettle();
      await openDetail(tester, press);
      await tester.tap(find.byKey(const Key('pedal_choice_group_sessions')));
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
      // A name that does not say what it does has a line under it (SEG-290).
      expect(
        find.text('Saves this session and starts an empty one'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('pedal_choice_session:save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_save')));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.saveSession),
      );
    });

    testWidgets("an instrument's action is named by its instrument", (
      tester,
    ) async {
      final state = looper.state;
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: state.tracks,
          status: state.status,
          liveSources: const [
            LiveSource.instrument(slot: 0, instrument: 'a', name: 'Warm pad'),
          ],
        ),
      );
      store.values['pedal.setup'] = const PedalSetup()
          .withCustom(
            PedalButton.track1,
            bank: 0,
            pair: const ControlGesturePair(
              press: InstrumentNoteAction(
                instrument: 'a',
                notes: [60],
                hold: InstrumentHold.held,
              ),
              hold: InstrumentSustainAction(
                instrument: 'gone',
                hold: InstrumentHold.latch,
              ),
            ),
          )
          .encode();
      await pump(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PedalSetupPage)),
      );
      expect(
        find.descendant(
          of: find.byKey(press),
          matching: find.textContaining('Warm pad'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(hold),
          matching: find.textContaining(l10n.bindingRemovedInstrument),
        ),
        findsOneWidget,
      );
    });

    testWidgets('assigns a press from the shared catalogue', (tester) async {
      await pump(tester);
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

    testWidgets('assigns a hold on a pedal that has no bank', (tester) async {
      await pump(tester);
      await tapCap(tester, PedalButton.undo);
      await choose(
        tester,
        field: hold,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.undo, bank: 0).hold,
        const CommandAction(ControlCommand.stop),
      );
    });

    testWidgets('a renamed track renames the assignment that names it', (
      tester,
    ) async {
      await pump(tester);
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
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      // The first tap selects BANK, the second shows bank B.
      await tapCap(tester, PedalButton.bank);
      await tapCap(tester, PedalButton.bank);
      await tapCap(tester, PedalButton.track1);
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
  });

  group('Clear custom assignments', () {
    testWidgets('clears both banks, and has nothing to clear on an empty map', (
      tester,
    ) async {
      store.values['pedal.setup'] = const PedalSetup().encode();
      await pump(tester);
      const clear = Key('pedal_setup_clear_custom');
      const confirm = Key('pedal_setup_clear_confirm');
      // With nothing assigned the dialog still opens, for the default
      // map; its Clear action has nothing to do.
      await tester.tap(find.byKey(clear));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SystemButton>(find.byKey(confirm)).onPressed,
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
      // The first tap selects BANK, the second shows bank B.
      await tapCap(tester, PedalButton.bank);
      await tapCap(tester, PedalButton.bank);
      await tapCap(tester, PedalButton.track1);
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
            leds: const PedalLedMap().withColour(PedalLight.playing, ledRed),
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
        await tester.tap(find.byKey(open));
        await tester.pumpAndSettle();
        expect(
          tester.widget<SystemButton>(find.byKey(useDefault)).onPressed,
          isNull,
        );
        expect(
          tester
              .widget<SystemButton>(
                find.byKey(const Key('pedal_setup_clear_confirm')),
              )
              .onPressed,
          isNotNull,
        );
      });
    });

    testWidgets('Restore assignments preserves a later MODE edit', (
      tester,
    ) async {
      await pump(tester);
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
      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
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
      await choose(
        tester,
        field: press,
        group: 'transport',
        choice: 'command:stop',
      );
      await tester.tap(find.byKey(press));
      await tester.pumpAndSettle();
      await openDetail(tester, press);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_save')));
      await tester.pumpAndSettle();
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).press,
        const CommandAction(ControlCommand.stop),
      );
    });

    testWidgets('None clears the gesture', (tester) async {
      store.values['pedal.setup'] = const PedalSetup().encode();
      await pump(tester);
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
      expect(control.state.pedalSetup.hasCustomAssignments, isFalse);
    });
  });

  testWidgets('the board follows published LEDs independently of edit '
      'selection', (tester) async {
    await pump(tester);
    final off = SetupPalette.standard.switchOff;
    Color led(PedalButton button) =>
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(Key('pedal_setup_led_${button.name}')),
                    )
                    .decoration
                as BoxDecoration)
            .color!;
    const lit = Color(0xFF28A0DC);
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
        expect(
          led(other),
          other == button ? lit : off,
          reason: '${button.name} -> ${other.name}',
        );
      }
    }
    // Editing another pedal does not publish a command or light its LED.
    await tapCap(tester, PedalButton.track2);
    expect(led(PedalButton.track2), off);
    expect(capSelected(tester, PedalButton.track2), isTrue);

    pedal.pushState(PedalStateFrame.blank().copyWith(activeButtonMask: 0x3ff));
    await tester.pumpAndSettle();
    // The first tap selects BANK, the second shows bank B.
    await tapCap(tester, PedalButton.bank);
    await tapCap(tester, PedalButton.bank);
    for (final button in kTrackSwitches) {
      expect(led(button), off, reason: 'Draft bank B is not live bank A');
    }
    expect(led(PedalButton.stop), isNot(off));
    pedal.goodbye();
    await tester.pumpAndSettle();
    for (final button in PedalButton.values) {
      expect(led(button), off);
    }
  });

  testWidgets('desktop picker attaches its visible scrollbar', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(hold));
    await tester.pumpAndSettle();
    await openDetail(tester, hold);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('pedal_choice_picker')), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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
    await selectMode(tester);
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
    await selectMode(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    store.pending = Completer<void>();
    await tester.tap(find.byKey(save));
    await tester.pump();
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);
    expect(tester.widget<SetupMorphButton>(find.byKey(save)).onTap, isNull);
    expect(tester.widget<SetupButton>(find.byKey(cancel)).onTap, isNull);
    await tester.tap(
      find.byKey(const Key('pedal_setup_cap_track1')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(selectedName(tester), 'Mode pedal');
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
    await selectMode(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    store.failRestore = true;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(find.byKey(const Key('pedal_setup_save_uncertain')), findsOneWidget);
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pedal_setup_save_uncertain')), findsOneWidget);
    expect(tester.widget<SetupMorphButton>(find.byKey(save)).onTap, isNotNull);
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
    await selectMode(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    control.emit(control.state.copyWith(pedalSetupRuntimeUnsaved: true));
    await tester.pump();
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetupRuntimeUnsaved, isTrue);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsOneWidget);
    expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);
    expect(tester.widget<SetupMorphButton>(find.byKey(save)).onTap, isNotNull);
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

      await selectMode(tester);
      await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_setup_unavailable')), findsOneWidget);
      expect(await settings.loadPedalSetup(), damaged);
      expect(
        tester.widget<SetupMorphButton>(find.byKey(save)).onTap,
        isNotNull,
      );

      store.refuse = true;
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(control.state.pedalSetupUnavailable, isTrue);
      expect(await settings.loadPedalSetup(), damaged);
      // The message place holds one message: the failed Save outranks the
      // unreadable setup, which the draft still replaces.
      expect(find.byKey(const Key('pedal_setup_save_failed')), findsOneWidget);
      expect(find.byKey(const Key('pedal_setup_unavailable')), findsNothing);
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

  testWidgets('the recovery warning leaves the title row buttons reachable', (
    tester,
  ) async {
    await pump(tester);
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
      expect(warning.right, lessThanOrEqualTo(rect.left));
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
    await selectMode(tester);
    await choose(tester, field: press, group: 'modes', choice: 'mode_fx');
    store.refuse = true;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    expect(await settings.loadPedalSetup(), PedalSetup.fresh.encode());
    expect(find.byKey(const Key('pedal_setup_saved')), findsNothing);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsOneWidget);
    expect(tester.widget<SetupMorphButton>(find.byKey(save)).onTap, isNotNull);
    store.refuse = false;
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(control.state.pedalSetup.modePress, InteractionMode.fx);
    expect(find.byKey(const Key('pedal_setup_save_failed')), findsNothing);
    expect(find.byKey(const Key('pedal_setup_saved')), findsOneWidget);
  });
}
