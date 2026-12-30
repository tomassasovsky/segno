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
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/standard_palettes.dart';
import '../helpers/test_log.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

/// A store whose write of the pedal setup waits for [saving] to complete
/// once it is set, so a Save can be drawn while it is in flight.
class _HeldStore extends FakeKeyValueStore {
  Completer<void>? saving;
  bool refuseHoldTime = false;

  @override
  Future<void> setInt(String key, int value) async {
    if (refuseHoldTime && key == 'pedal.long_press_ms') {
      throw Exception('storage unavailable');
    }
    await super.setInt(key, value);
  }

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
    when(() => looper.bounceRevision).thenReturn(0);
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
    bool sheet = false,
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
            ...standardPalettes,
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
            child: sheet
                ? const SetupSheetPage(child: PedalSetupPage())
                : const PedalSetupPage(),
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
    final tab = find.byKey(Key('pedal_choice_group_$group'));
    if (tab.evaluate().isNotEmpty) {
      await tester.tap(tab);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(Key('pedal_choice_$choice')));
    await tester.pumpAndSettle();
  }

  testWidgets('a track pedal, as the Pedals tab opens', (tester) async {
    await pump(tester);
    await shot(tester, 'track');
  }, skip: !rendersScreenshots);

  // Appearance › Setup opens as › Sheet: the page at full size in the
  // sheet, its body scrolling.
  testWidgets('in the Setup sheet', (tester) async {
    await pump(tester, sheet: true);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_sheet_pedals.png'),
    );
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

  testWidgets('MODE, its two modes and its note', (tester) async {
    await pump(tester);
    await tapCap(tester, 'mode');
    await shot(tester, 'mode');
  }, skip: !rendersScreenshots);

  testWidgets('MODE, Spanish', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await tapCap(tester, 'mode');
    await shot(tester, 'mode_es');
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
    await tapCap(tester, 'mode');
    await choose(
      tester,
      field: 'pedal_setup_press',
      group: 'modes',
      choice: 'mode_fx',
    );
    final saving = store.saving = Completer<void>();
    await tester.tap(find.byKey(const Key('pedal_setup_save')));
    await tester.pump();
    await shot(tester, 'saving');
    saving.complete();
    await tester.pumpAndSettle();
  }, skip: !rendersScreenshots);

  testWidgets('Hold time, a new one chosen', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_hold_time_long')));
    await tester.pumpAndSettle();
    await shot(tester, 'hold_time');
  }, skip: !rendersScreenshots);

  testWidgets('Hold time, not saved', (tester) async {
    await pump(tester, heldStore: _HeldStore()..refuseHoldTime = true);
    await tester.tap(find.byKey(const Key('pedal_setup_hold_time_long')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_setup_save')));
    await tester.pumpAndSettle();
    await shot(tester, 'hold_time_failed');
  }, skip: !rendersScreenshots);

  testWidgets('a track pedal, Spanish', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await shot(tester, 'track_es');
  }, skip: !rendersScreenshots);

  testWidgets('Clear custom assignments asks before it empties the draft', (
    tester,
  ) async {
    await pump(tester);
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

  testWidgets('Back with unsaved changes asks first (SEG-244)', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_clear_custom')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_setup_clear_confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('setup_leading')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/pedal_setup_leave.png'),
    );
  }, skip: !rendersScreenshots);
}
