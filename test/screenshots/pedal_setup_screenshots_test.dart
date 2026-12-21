@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

/// A store whose write of the pedal setup waits for [saving] to complete
/// once it is set, so a Save can be drawn while it is in flight.
class _HeldStore extends FakeKeyValueStore {
  Completer<void>? saving;

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'pedal.setup') await saving?.future;
    await super.setString(key, value);
  }
}

/// Settings > Pedals, drawn at the console's own size.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  late _MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late SettingsRepository settings;

  setUp(() {
    looper = _MockLooperRepository();
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.laneCount(any())).thenAnswer((call) {
      final channel = call.positionalArguments.first as int;
      return looper.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.lanes
              .length ??
          0;
    });
    looperStates = StreamController<LooperState>.broadcast();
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
    bool unreadable = false,
    Locale? locale,
    FakeKeyValueStore? heldStore,
  }) async {
    final store = heldStore ?? FakeKeyValueStore();
    if (unreadable) {
      store.values['pedal.setup'] = '{"trackHold":"unknown-hold"}';
    }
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
    final pedal = PedalRepository(NoopPedalLink());
    final pedalCubit = PedalCubit(pedal: pedal);
    addTearDown(() => unawaited(pedalCubit.close()));
    final ownedFade = testFadeSettings();
    final control = ControlCubit(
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
    final tracks = TracksCubit(settings: settings);
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(tracks.close()));
    await control.load();

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          fontFamily: SurfaceTheme.displayFont,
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
            child: const ControlOwnersScope(child: PedalSetupPage()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) => expectLater(
    find.byType(PedalSetupPage),
    matchesGoldenFile('goldens/pedal_setup_$name.png'),
  );

  Future<void> tapCap(WidgetTester tester, String button) async {
    await tester.tap(find.byKey(Key('pedal_setup_cap_$button')));
    await tester.pumpAndSettle();
  }

  Future<void> choose(
    WidgetTester tester, {
    required String field,
    required String group,
    required String choice,
  }) async {
    await tester.tap(find.byKey(Key(field)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('pedal_choice_group_$group')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('pedal_choice_$choice')));
    await tester.pumpAndSettle();
  }

  testWidgets('a track pedal, as the Pedals tab opens', (tester) async {
    await pump(tester);
    await shot(tester, 'track');
  }, skip: !rendersScreenshots);

  testWidgets('a track pedal in bank B', (tester) async {
    await pump(tester);
    // The first tap selects BANK, the second shows the other bank.
    await tapCap(tester, 'bank');
    await tapCap(tester, 'bank');
    await tapCap(tester, 'track1');
    await shot(tester, 'track_bank_b');
  }, skip: !rendersScreenshots);

  testWidgets('REC / PLAY, with its hold in Record and Mute', (tester) async {
    await pump(tester);
    await tapCap(tester, 'recPlay');
    await shot(tester, 'rec_play');
  }, skip: !rendersScreenshots);

  testWidgets('STOP, fixed in Record and Mute', (tester) async {
    await pump(tester);
    await tapCap(tester, 'stop');
    await shot(tester, 'stop');
  }, skip: !rendersScreenshots);

  testWidgets('a track pedal whose FX mode list fills more than one page '
      '(SEG-197)', (tester) async {
    final store = FakeKeyValueStore();
    store.values['pedal.setup'] = PedalSetup.fresh
        .withFxControls(
          const PedalBindingKey(button: PedalButton.track1, bank: 0),
          ExternalControls(
            activations: [
              for (var channel = 0; channel < 8; channel++)
                ExternalActivation(
                  target: FxChainTarget(
                    FxAddress(stage: FxStage.track, index: channel),
                  ),
                ),
              const ExternalActivation(
                target: FxChainTarget(FxAddress(stage: FxStage.allTracks)),
              ),
              const ExternalActivation(
                target: FxChainTarget(FxAddress(stage: FxStage.output)),
                condition: ExternalCondition.held,
              ),
            ],
          ),
        )
        .encode();
    await pump(tester, heldStore: store);
    await shot(tester, 'track_controls_more');
  }, skip: !rendersScreenshots);

  testWidgets('STOP with no FX mode controls yet (SEG-197)', (tester) async {
    await pump(tester);
    await tapCap(tester, 'stop');
    await shot(tester, 'stop_empty_controls');
  }, skip: !rendersScreenshots);

  testWidgets('a control that does not fit, refused at Add (SEG-197)', (
    tester,
  ) async {
    const drive = FxSlotTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'drive-1',
    );
    when(() => looper.allTrackChains())
        .thenReturn(const {0: FxChainEnvelope()});
    when(() => looper.trackEffects(0)).thenReturn([
      BuiltInEffect(
        type: TrackEffectType.drive,
        slotId: 'drive-1',
        module: 'Overdrive',
      ),
    ]);
    registerFallbackValue(<FxControlReach>[]);
    when(() => looper.fxReachFits(any())).thenReturn(false);
    await pump(tester);
    await tapCap(tester, 'stop');
    for (final key in [
      'external_add_control',
      'expression_kind_recordedTrack',
      'expression_destination_track:0',
      'external_pick_${externalControlKey(drive)}',
    ]) {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }
    await shot(tester, 'over_budget');
  }, skip: !rendersScreenshots);

  testWidgets('MODE, its two modes and its note', (tester) async {
    await pump(tester);
    await tapCap(tester, 'mode');
    await shot(tester, 'mode');
  }, skip: !rendersScreenshots);

  testWidgets('BANK, its note', (tester) async {
    await pump(tester);
    await tapCap(tester, 'bank');
    await shot(tester, 'bank');
  }, skip: !rendersScreenshots);

  testWidgets('Mode choices', (tester) async {
    await pump(tester);
    await tapCap(tester, 'mode');
    await tester.tap(find.byKey(const Key('pedal_setup_hold')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/pedal_setup_picker.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Unreadable assignments require a replacement Save', (
    tester,
  ) async {
    await pump(tester, unreadable: true);
    await shot(tester, 'unavailable');
  }, skip: !rendersScreenshots);

  testWidgets('Saving: Save reads Saving until storage answers', (
    tester,
  ) async {
    final store = _HeldStore();
    await pump(tester, heldStore: store);
    await choose(
      tester,
      field: 'pedal_setup_press',
      group: 'transport',
      choice: 'command:stop',
    );
    final saving = store.saving = Completer<void>();
    await tester.tap(find.byKey(const Key('pedal_setup_save')));
    await tester.pump();
    await shot(tester, 'saving');
    saving.complete();
    await tester.pumpAndSettle();
  }, skip: !rendersScreenshots);

  group('a While held note with a Hold beside it, which Save refuses', () {
    setUp(() {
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
    });

    for (final (locale, name) in const [
      (Locale('en'), 'held_conflict'),
      (Locale('es'), 'held_conflict_es'),
    ]) {
      testWidgets('$locale', (tester) async {
        final store = FakeKeyValueStore();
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
              ),
            )
            .encode();
        await pump(tester, locale: locale, heldStore: store);
        await choose(
          tester,
          field: 'pedal_setup_hold',
          group: 'transport',
          choice: 'command:stop',
        );
        await shot(tester, name);
      }, skip: !rendersScreenshots);
    }
  });

  testWidgets('a track pedal, Spanish', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await shot(tester, 'track_es');
  }, skip: !rendersScreenshots);

  testWidgets('Clear custom assignments asks before it empties the draft', (
    tester,
  ) async {
    await pump(tester);
    await choose(
      tester,
      field: 'pedal_setup_press',
      group: 'transport',
      choice: 'command:stop',
    );
    await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/pedal_setup_clear.png'),
    );
  }, skip: !rendersScreenshots);

  // The dialog that puts the default map back (#1908), in Spanish for its
  // longer labels.
  testWidgets('Clear custom assignments, Spanish', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/pedal_setup_clear_es.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('LED colors: one mode, per group and state', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_context_leds')));
    await tester.pumpAndSettle();
    await shot(tester, 'leds');
  }, skip: !rendersScreenshots);

  testWidgets('LED colors: Mute mode', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_context_leds')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_led_mode_mute')));
    await tester.pumpAndSettle();
    await shot(tester, 'leds_mute');
  }, skip: !rendersScreenshots);

  testWidgets('LED color editor', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_context_leds')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_led_state_recording')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/pedal_setup_color_editor.png'),
    );
  }, skip: !rendersScreenshots);

  // A Custom assignment's own colours, mixed from the Pedals tab.
  testWidgets('The colour editor on a Custom assignment', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_color_lit')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/pedal_setup_leds_custom.png'),
    );
  }, skip: !rendersScreenshots);
}
