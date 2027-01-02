import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/midi_setup_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/fx/fx_pedal_assignments_page.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../companion/helpers/full_disk.dart';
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

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockMidiDevices extends Mock implements MidiDeviceRepository;

TrackEffect _fx(String slotId, TrackEffectType type) =>
    BuiltInEffect(type: type, slotId: slotId);

/// The Master chain, which every rig has — the one target that is always
/// offerable, so a test never depends on a configured stage existing.
const _master = FxAddress(stage: FxStage.output);

void main() {
  late _MockLooperRepository looper;
  late TracksCubit tracks;
  late StreamController<LooperState> looperStates;
  late _MockMidiDevices midiDevices;
  late StreamController<MidiConnection> connections;
  late StreamController<void> activity;
  late ControlCubit control;
  late PedalRepository pedal;
  late MidiSetupCubit midi;
  late NoticesCubit notices;
  late SettingsRepository settings;
  late List<TrackEffect> masterChain;

  setUp(() {
    tracks = TracksCubit(
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    looper = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    when(() => looper.fxReachFits(any())).thenReturn(true);
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.bounceRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.laneCount(any())).thenReturn(1);
    looperStates = StreamController<LooperState>.broadcast();
    masterChain = [
      _fx('slot-drive', TrackEffectType.drive),
      _fx('slot-reverb', TrackEffectType.reverb),
    ];
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.monitorChanges).thenAnswer((_) => const Stream.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.state).thenReturn(
      LooperState(
        tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
        outputBusCount: 1,
        status: const EngineStatus(sampleRate: 48000),
      ),
    );
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    when(() => looper.allTrackChains()).thenReturn(const {});
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.outputEffects(0)).thenAnswer((_) => masterChain);
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.outputChainEnabled(any())).thenReturn(true);
    when(() => looper.allTracksChainEnabled).thenReturn(true);
    when(() => looper.outputChainEnvelope(0))
        .thenReturn(const FxChainEnvelope());
    when(() => looper.outputChainEnabled(any())).thenReturn(true);
    when(() => looper.setMasterGain(any())).thenReturn(EngineResult.ok);

    midiDevices = _MockMidiDevices();
    connections = StreamController<MidiConnection>.broadcast();
    activity = StreamController<void>.broadcast();
    when(() => midiDevices.connections).thenAnswer((_) => connections.stream);
    when(() => midiDevices.messages).thenAnswer((_) => const Stream.empty());
    when(() => midiDevices.activity).thenAnswer((_) => activity.stream);
    when(() => midiDevices.connection).thenReturn(const MidiConnection());
    when(() => midiDevices.sessions).thenReturn(const {});
    when(() => midiDevices.select(any())).thenAnswer((_) async {});
  });

  tearDown(() async {
    await looperStates.close();
    await connections.close();
    await activity.close();
  });

  /// Mounts the FX page's pedal assignments with the providers the app
  /// gives it.
  Future<void> pump(
    WidgetTester tester, {
    MidiConnection connection = const MidiConnection(),
    Size size = const Size(1920, 1080),
    PedalLink? pedalLink,
    SettingsRepository? pedalSettings,
    Locale? locale,
    KeyValueStore? store,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    when(() => midiDevices.connection).thenReturn(connection);

    settings = SettingsRepository(store: store ?? FakeKeyValueStore());
    final performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: FakeAudioEngine(),
      exportsRoot: () async => '.',
    );
    addTearDown(performance.dispose);
    pedal = PedalRepository(pedalLink ?? NoopPedalLink());
    addTearDown(pedal.dispose);
    final mixSettings = testMixSettings(looper, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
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
      midiDevices: midiDevices,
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
    midi = MidiSetupCubit(repository: midiDevices);
    notices = NoticesCubit();
    addTearDown(() => unawaited(notices.close()));
    // unawaited: awaiting a cubit close inside a testWidgets body deadlocks on
    // the binding's stream cancellation (flutter/flutter#139870).
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(midi.close()));

    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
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
              BlocProvider.value(value: midi),
              BlocProvider.value(value: tracks),
              // The tray asks the link whether a CTRL pedal could deliver: a
              // rig with no MIDI is still bindable from the console.
              BlocProvider(create: (_) => PedalCubit(pedal: pedal)),
              BlocProvider.value(value: notices),
            ],
            child: const FxPedalAssignmentsPage(),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(FxPedalAssignmentsPage)));

  group('Pedals in FX mode (FxPedals)', () {
    final chain = const FxChainTarget(_master).canonicalString();

    Future<void> open(WidgetTester tester, PedalButton button) async {
      await tester.tap(find.byKey(Key('pedal_switch_${button.name}')));
      await tester.pumpAndSettle();
    }

    testWidgets('the front row holds the track switches and the rear row '
        'Clear', (tester) async {
      await pump(tester);
      for (final button in [
        PedalButton.track1,
        PedalButton.track2,
        PedalButton.track3,
        PedalButton.track4,
      ]) {
        expect(
          find.descendant(
            of: find.byKey(const Key('fx_pedals_front')),
            matching: find.byKey(Key('pedal_switch_${button.name}')),
          ),
          findsOneWidget,
        );
      }
      expect(
        find.descendant(
          of: find.byKey(const Key('fx_pedals_rear')),
          matching: find.byKey(const Key('pedal_switch_clear')),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Rec/Play, Stop, Undo, Mode and Bank keep their jobs and are '
        'not listed', (tester) async {
      await pump(tester);
      for (final button in [
        PedalButton.recPlay,
        PedalButton.stop,
        PedalButton.undo,
        PedalButton.mode,
        PedalButton.bank,
      ]) {
        expect(find.byKey(Key('pedal_switch_${button.name}')), findsNothing);
      }
    });

    testWidgets('a switch with nothing on it says so', (tester) async {
      await pump(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('pedal_switch_track1')),
          matching: find.text(l10nOf(tester).editPanelNothing),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a tap opens the sheet with every chain, rack and effect', (
      tester,
    ) async {
      await pump(tester);
      expect(find.byKey(const Key('pedal_assign_sheet')), findsNothing);
      await open(tester, PedalButton.track1);

      expect(find.byKey(const Key('pedal_assign_sheet')), findsOneWidget);
      expect(find.byKey(Key('pedal_target_$chain')), findsOneWidget);
      final slot = const FxSlotTarget(
        address: _master,
        slotId: 'slot-drive',
      ).canonicalString();
      expect(find.byKey(Key('pedal_target_$slot')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(Key('pedal_target_$slot')),
          matching: find.text('Drive'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a target that cannot be saved is not assigned, and a notice '
        'says so', (tester) async {
      final disk = FullDisk();
      await pump(tester, store: disk);
      await open(tester, PedalButton.clear);
      disk.full = true;

      await tester.tap(find.byKey(Key('pedal_target_$chain')));
      await tester.pumpAndSettle();

      expect(control.state.globalBindings.isEmpty, isTrue);
      expect(notices.state.message?.notice.id, AppNoticeId.fx);
    });

    testWidgets('choosing a target assigns it; choosing it again or Nothing '
        'clears it', (tester) async {
      await pump(tester);
      await open(tester, PedalButton.clear);
      const key = PedalBindingKey(button: PedalButton.clear);

      await tester.tap(find.byKey(Key('pedal_target_$chain')));
      await tester.pumpAndSettle();
      expect(
        control.state.globalBindings.bindings
            .where((b) => b.key == key)
            .map((b) => b.target),
        [chain],
      );
      await tester.tap(find.byKey(Key('pedal_target_$chain')));
      await tester.pumpAndSettle();
      expect(
        control.state.globalBindings.bindings.where((b) => b.key == key),
        isEmpty,
      );

      await tester.tap(find.byKey(Key('pedal_target_$chain')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_target_none')));
      await tester.pumpAndSettle();
      expect(
        control.state.globalBindings.bindings.where((b) => b.key == key),
        isEmpty,
      );
    });

    testWidgets('a rack is named by its own name, and its switch says it '
        'is the whole sound (#1711)', (tester) async {
      const chords = FxRack(id: 'rack-b', name: 'Soft Chords');
      masterChain = [
        BuiltInEffect(
          type: TrackEffectType.drive,
          slotId: 'slot-drive',
          rack: chords,
        ),
      ];
      await pump(tester);
      await open(tester, PedalButton.track1);
      final rack = const FxRackTarget(
        address: _master,
        rackId: 'rack-b',
      ).canonicalString();
      await tester.tap(find.byKey(Key('pedal_target_$rack')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_assign_done')));
      await tester.pumpAndSettle();

      final row = find.byKey(const Key('pedal_switch_track1'));
      expect(
        find.descendant(of: row, matching: find.text('Soft Chords')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.textContaining(l10nOf(tester).fxPedalsWholeSound),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the front row shows the bank the plate is on, and binds '
        'that bank', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.text(l10n.controlTrackSwitchLegend(1)), findsOneWidget);

      control.toggleBank();
      await tester.pumpAndSettle();
      for (var n = 5; n <= 8; n++) {
        expect(find.text(l10n.controlTrackSwitchLegend(n)), findsOneWidget);
      }

      await open(tester, PedalButton.track2);
      await tester.tap(find.byKey(Key('pedal_target_$chain')));
      await tester.pumpAndSettle();
      expect(
        control.state.globalBindings.bindings.single.key,
        const PedalBindingKey(button: PedalButton.track2, bank: 1),
      );
    });

    testWidgets('while it is open FX mode stays on Tracks, where Bank turns '
        'the bank it edits (SEG-298)', (tester) async {
      when(() => looper.cancelArm(channel: any(named: 'channel')))
          .thenReturn(EngineResult.ok);
      await pump(tester);
      control
        ..setMode(InteractionMode.fx)
        ..switchFootFxDomain();
      expect(control.state.footFx.domain, FootMixerDomain.tracks);
      await tester.pumpWidget(const SizedBox());
      control.switchFootFxDomain();
      expect(control.state.footFx.domain, FootMixerDomain.inputs);
    });

    testWidgets('a binding whose target is gone says so', (tester) async {
      await pump(tester);
      await control.setGlobalBindings(
        PedalBindingSet([
          PedalBinding(
            key: const PedalBindingKey(button: PedalButton.track1, bank: 0),
            target: const FxSlotTarget(
              address: _master,
              slotId: 'slot-deleted',
            ).canonicalString(),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('pedal_switch_track1')),
          matching: find.text(l10nOf(tester).controlTargetMissing),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the sheet fades in, and stays drawn while it closes', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('pedal_switch_track1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final opening = tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.byKey(const Key('pedal_assign_sheet')),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;
      expect(opening, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();

      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byKey(const Key('pedal_assign_sheet')), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_assign_sheet')), findsNothing);
    });
  });
}
