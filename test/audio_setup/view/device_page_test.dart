import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/standard_palettes.dart';
import '../../helpers/test_log.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

/// The host's own list: a Scarlett reported in both directions with its real
/// channel counts, the built-in pair, and a playback-only device.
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
  // No capture half at all, and no count either — the two ways a device can
  // fail to answer, in one row.
  AudioDevice(id: 'hdmi-out', name: 'HDMI', isDefault: false, isInput: false),
];

const _open = EngineStatus(
  isConnected: true,
  deviceName: 'Scarlett 18i20',
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 18,
  outputChannels: 20,
  devicePresent: true,
  latencyState: LatencyState.done,
  measuredLatencyMs: 7.42,
  recordOffsetFrames: 64,
);

const _applied = AudioApplyResult(
  status: AudioApplyStatus.applied,
  result: EngineResult.ok,
);

void main() {
  late TempoSettings tempoOwner;
  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late SettingsRepository settings;
  late AudioSetupCubit audio;
  late InputsCubit inputs;
  late RecordTimingCubit quantize;
  late RecordSettings options;
  late TempoCubit tempo;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  var confirmedCountIn = 1;
  var confirmedSoundStart = false;
  var startRecovering = false;
  var startCaptureLocked = false;

  /// The engine's own state stream, so a test can push a tick and watch the
  /// face react — the negotiation cases need it.
  late StreamController<LooperState> engine;

  setUpAll(() {
    registerFallbackValue(<int>{});
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.off);
    registerFallbackValue(<int, RecordTiming>{});
    registerFallbackValue(const EngineConfig());
    registerFallbackValue(const LooperRecordPressed(0));
    registerFallbackValue(RecordStartEditKind.restore);
  });

  setUp(() {
    confirmedCountIn = 1;
    confirmedSoundStart = false;
    startRecovering = false;
    startCaptureLocked = false;
    confirmedTiming = RecordTiming.immediately;
    rememberedDivision = GridDivision.off;
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    when(() => repository.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickModeCaptureLocked).thenReturn(false);
    when(() => repository.clickModeSettled).thenReturn(true);
    when(() => repository.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordStartSettingsSettled).thenReturn(true);
    when(() => repository.recordStartRecoveryRequired)
        .thenAnswer((_) => startRecovering);
    when(() => repository.recordStartCaptureLocked)
        .thenAnswer((_) => startCaptureLocked);
    when(() => repository.recordStartSettings).thenAnswer(
      (_) => (countInBars: confirmedCountIn, soundStart: confirmedSoundStart),
    );
    when(() => repository.recordStartRestartIntent).thenAnswer(
      (_) => (countInBars: confirmedCountIn, soundStart: confirmedSoundStart),
    );
    when(() => repository.settleRecordStartSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(
      () => repository.setRecordStartSettings(
        countInBars: any(named: 'countInBars'),
        soundStart: any(named: 'soundStart'),
        editKind: any(named: 'editKind'),
        releasedSettings: any(named: 'releasedSettings'),
      ),
    ).thenAnswer((call) {
      confirmedCountIn = call.namedArguments[#countInBars] as int;
      confirmedSoundStart = call.namedArguments[#soundStart] as bool;
      return EngineResult.ok;
    });
    engine = StreamController<LooperState>.broadcast();
    addTearDown(engine.close);
    when(() => repository.looperState).thenAnswer((_) => engine.stream);
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.state).thenReturn(const LooperState(status: _open));
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.recordLengthCaptureLocked).thenReturn(false);
    when(() => repository.clickVolumeSettled).thenReturn(true);
    when(() => repository.clickVolumeRecoveryRequired).thenReturn(false);
    when(() => repository.sessionTransport).thenAnswer(
      (_) => TransportState(
        recordTiming: confirmedTiming,
        quantizeDiv: rememberedDivision,
        countInBars: confirmedCountIn,
        autoRecord: confirmedSoundStart,
      ),
    );
    when(() => repository.lastEngineConfig).thenReturn(
      const EngineConfig(
        sampleRate: 48000,
        bufferFrames: 128,
        playbackDeviceId: 'scarlett-out',
        captureDeviceId: 'scarlett-in',
      ),
    );
    when(() => repository.applyAudioConfig(any())).thenReturn(_applied);
    when(() => repository.fxRoomAt(any(), any())).thenReturn(1 << 30);
    when(() => repository.setRecordOffset(any())).thenReturn(EngineResult.ok);
    when(repository.detectLoopback).thenReturn(const LoopbackInfo.none());
    when(repository.devices).thenReturn(_devices);
    when(() => repository.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordTimingSettingsSettled).thenReturn(true);
    when(() => repository.recordTimingRecoveryRequired).thenReturn(false);
    when(() => repository.recordTimingCaptureLocked).thenReturn(false);
    when(() => repository.defaultRecordTiming)
        .thenAnswer((_) => confirmedTiming);
    when(() => repository.trackRecordTimingOverrides).thenReturn(const {});
    when(() => repository.recordTimingRestartIntent).thenAnswer(
      (_) => (
        defaultTiming: confirmedTiming,
        rememberedDivision: rememberedDivision,
        trackOverrides: const <int, RecordTiming>{},
      ),
    );
    when(() => repository.settleRecordTimingSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(
      () => repository.setRecordTimingSettings(
        defaultTiming: any(named: 'defaultTiming'),
        rememberedDivision: any(named: 'rememberedDivision'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
        editMask: any(named: 'editMask'),
      ),
    ).thenAnswer((call) {
      confirmedTiming = call.namedArguments[#defaultTiming] as RecordTiming;
      rememberedDivision =
          call.namedArguments[#rememberedDivision] as GridDivision;
      return EngineResult.ok;
    });
    when(
      () => repository.setRecordTiming(
        any(),
        releasedTiming: any(named: 'releasedTiming'),
      ),
    ).thenAnswer((call) {
      confirmedTiming = call.positionalArguments.single as RecordTiming;
      if (confirmedTiming.quantize) {
        rememberedDivision = confirmedTiming.division;
      }
      return EngineResult.ok;
    });
    when(() => repository.setRecDub(enabled: any(named: 'enabled')))
        .thenReturn(EngineResult.ok);
    when(() => repository.setTakeSnap(enabled: any(named: 'enabled')))
        .thenReturn(EngineResult.ok);
    when(() => repository.setRhythmTracks(any())).thenReturn(EngineResult.ok);
    when(() => repository.setClickOutput(any())).thenReturn(EngineResult.ok);
    when(() => repository.setClickVolume(any())).thenReturn(EngineResult.ok);
  });

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(DevicePage)));

  /// Mounts the Device page with the providers the app gives it.
  ///
  /// 1920x1080, deliberately: this face is drawn for that surface, and the
  /// default 800x600 test view pushes the lower rows below the fold where a
  /// tap lands on nothing.
  Future<void> pump(
    WidgetTester tester, {
    LooperState looper = const LooperState(status: _open),
    bool loadRecordStart = true,
    bool sharedPort = false,
    bool effectsFailed = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    when(() => bloc.state).thenReturn(looper);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: looper);

    settings = SettingsRepository(store: FakeKeyValueStore());
    audio = AudioSetupCubit(
      log: silentLog,
      repository: repository,
      settings: settings,
      guards: GuardRegistry(),
      backing: testBackingRepository(),
      // No periodic re-enumeration: a timer live for the length of the test
      // body fails the binding's invariant check before any tearDown runs.
      deviceRefreshInterval: Duration.zero,
      cardSharesTouchController: (_) => sharedPort,
    );
    inputs = InputsCubit(settings: settings, repository: repository);
    final quantizeOwner = RecordTimingSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    addTearDown(() => unawaited(quantizeOwner.close()));
    quantize = RecordTimingCubit(settings: quantizeOwner);
    await quantizeOwner.load();
    options = RecordSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    tempoOwner = TempoSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final closeTempoOwner = tempoOwner.close;
    addTearDown(() => unawaited(closeTempoOwner()));
    tempo = TempoCubit(settings: tempoOwner);
    if (loadRecordStart) await tempoOwner.recordStartOwner.load();
    // unawaited: awaiting a cubit close inside a testWidgets body deadlocks on
    // the binding's stream cancellation (flutter/flutter#139870).
    addTearDown(() => unawaited(audio.close()));
    addTearDown(() => unawaited(inputs.close()));
    addTearDown(() => unawaited(quantize.close()));
    addTearDown(() => unawaited(options.close()));
    addTearDown(() => unawaited(tempo.close()));

    await tester.pumpWidget(
      MaterialApp(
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
          value: repository,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<LooperBloc>.value(value: bloc),
              BlocProvider.value(value: audio),
              BlocProvider.value(value: inputs),
              BlocProvider.value(value: quantize),
              BlocProvider(
                create: (_) => RecordOptionsCubit(settings: options),
              ),
              BlocProvider.value(value: tempo),
              BlocProvider(
                create: (_) => testFxCatalogueCubit(failed: effectsFailed),
                lazy: false,
              ),
            ],
            child: const DevicePage(),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  SetupOption chip(WidgetTester tester, Key key) =>
      tester.widget<SetupOption>(find.byKey(key));

  SetupMorphButton button(WidgetTester tester, Key key) =>
      tester.widget<SetupMorphButton>(find.byKey(key));

  testWidgets('an interface not plugged in since the start is not named by '
      'its id (SEG-315)', (tester) async {
    when(() => repository.state).thenReturn(const LooperState());
    when(() => repository.lastEngineConfig).thenReturn(
      const EngineConfig(playbackDeviceId: ':2,0', captureDeviceId: ':2,0'),
    );
    await pump(tester, looper: const LooperState());
    expect(
      tester.widget<Text>(find.byKey(const Key('device_name'))).data,
      'Audio interface',
    );
    expect(find.textContaining(':2,0'), findsNothing);
  });

  testWidgets('Routing says when the effects could not be loaded', (
    tester,
  ) async {
    SetupLinkRow routing() =>
        tester.widget<SetupLinkRow>(find.byKey(const Key('audio_routing_row')));
    await pump(tester, effectsFailed: true);
    await tester.pump();
    final l10n = l10nOf(tester);
    expect(routing().sub, l10n.fxCatalogueFailedRow);
    expect(routing().onTap, isNotNull);
  });

  // ------------------------------------------------------------- the header

  testWidgets('the blocks start under the band and span the body inset', (
    tester,
  ) async {
    await pump(tester);
    final l10n = l10nOf(tester);
    expect(find.text(l10n.setupIoTitle), findsOneWidget);
    final interface = tester.getRect(
      find.ancestor(
        of: find.text(l10n.setupIoInterface),
        matching: find.byType(SetupBlock),
      ),
    );
    expect(interface.left, 24);
    expect(interface.right, 1920 - 24);
    expect(interface.top, 112 + 14);
  });

  group('the interface', () {
    testWidgets('names the pinned interface, its counts and that it is there', (
      tester,
    ) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.text('Scarlett 18i20'), findsOneWidget);
      expect(find.text(l10n.setupIoChannels(18, 20)), findsOneWidget);
      expect(find.text(l10n.deviceConnected), findsOneWidget);
    });

    testWidgets('Change interface lists the interfaces, and a pick is drafted, '
        'not applied', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('device_change_interface')));
      await tester.pumpAndSettle();
      // One row per box, its counts once for both directions; unknown counts
      // say nothing.
      expect(find.text(l10n.audioDeviceChannels(18, 20)), findsOneWidget);
      expect(find.text('HDMI'), findsOneWidget);
      // The one in use is tagged; the page stays until Use.
      expect(find.text(l10n.audioChooseInUse), findsOneWidget);
      await tester.tap(find.byKey(const Key('audio_device_option_1')));
      await tester.pumpAndSettle();
      expect(audio.state.draft, isNull);
      expect(find.text(l10n.audioChooseUse('Built-in audio')), findsOneWidget);
      await tester.tap(find.byKey(const Key('audio_choose_use')));
      await tester.pumpAndSettle();

      expect(audio.state.draft?.playbackDeviceId, 'builtin-out');
      expect(audio.state.draft?.captureDeviceId, 'builtin-in');
      verifyNever(() => repository.applyAudioConfig(any()));
      expect(find.byKey(const Key('device_apply_row')), findsOneWidget);
    });

    testWidgets('a pinned interface the host has lost stays listed, greyed', (
      tester,
    ) async {
      when(repository.devices).thenReturn(const []);
      await pump(tester);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('device_change_interface')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.audioChooseNotPlugged), findsOneWidget);
    });

    for (final shared in [true, false]) {
      testWidgets('says to move it only from the shared USB port ($shared)', (
        tester,
      ) async {
        when(() => repository.lastEngineConfig).thenReturn(
          const EngineConfig(playbackDeviceId: ':2,0', captureDeviceId: ':2,0'),
        );
        when(repository.devices).thenReturn(const [
          AudioDevice(
            id: ':2,0',
            name: 'Scarlett 4i4 USB',
            isDefault: false,
            isInput: false,
          ),
        ]);
        await pump(tester, sharedPort: shared);
        // Dismissing the stage's message leaves the page's line.
        audio.dismissSharedPort();
        await tester.pump();
        expect(
          find.text(l10nOf(tester).sharedPortTitle('Scarlett 4i4 USB')),
          shared ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('every output off gets a banner, not silence', (tester) async {
      await pump(
        tester,
        looper: const LooperState(status: _open, outputEnabledMask: 0),
      );
      expect(find.text(l10nOf(tester).audioNoOutputsBanner), findsOneWidget);
    });
  });

  // --------------------------------------------------------- the buffer row

  group('the buffer row (#1529)', () {
    testWidgets('offers 32 to 512 as five equal options across the block, '
        'each with its length at the rate', (tester) async {
      await pump(tester);

      const sizes = [32, 64, 128, 256, 512];
      final rects = [
        for (final frames in sizes)
          tester.getRect(find.byKey(Key('device_buffer_$frames'))),
      ];
      for (var i = 1; i < rects.length; i++) {
        expect(rects[i].width, moreOrLessEquals(rects[0].width));
        expect(rects[i].left - rects[i - 1].right, moreOrLessEquals(10));
      }
      final l10n = l10nOf(tester);
      expect(find.text(l10n.setupIoBufferMs('2.7')), findsOneWidget);
      expect(find.text(l10n.setupIoBufferMs('10.7')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a console running 48 kHz / 32 shows 32 selected', (
      tester,
    ) async {
      const running = EngineStatus(
        isConnected: true,
        deviceName: 'Scarlett 18i20',
        sampleRate: 48000,
        bufferFrames: 32,
        devicePresent: true,
      );
      when(() => repository.state)
          .thenReturn(const LooperState(status: running));
      when(() => repository.lastEngineConfig).thenReturn(
        const EngineConfig(
          sampleRate: 48000,
          bufferFrames: 32,
          playbackDeviceId: 'scarlett-out',
          captureDeviceId: 'scarlett-in',
        ),
      );
      await pump(tester, looper: const LooperState(status: running));

      expect(chip(tester, const Key('device_buffer_32')).selected, isTrue);
      expect(chip(tester, const Key('device_buffer_64')).selected, isFalse);
      expect(find.text(l10nOf(tester).setupIoBufferMs('0.7')), findsOneWidget);
    });
  });

  // -------------------------------------------------------------- the draft

  group('the draft (pen 28/01)', () {
    testWidgets('tapping 256 shows Apply in the band, calling nothing; '
        'Cancel restores 128', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.byKey(const Key('device_apply_row')), findsNothing);

      await tester.tap(find.byKey(const Key('device_buffer_256')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('device_apply_row')), findsOneWidget);
      expect(find.text(l10n.setupIoApplyNote), findsOneWidget);
      expect(chip(tester, const Key('device_buffer_256')).selected, isTrue);
      verifyNever(() => repository.applyAudioConfig(any()));

      await tester.tap(find.byKey(const Key('device_apply_cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('device_apply_row')), findsNothing);
      expect(chip(tester, const Key('device_buffer_128')).selected, isTrue);
    });

    testWidgets('rate and buffer drafted together apply in one call', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_rate_96000')));
      await tester.tap(find.byKey(const Key('device_buffer_256')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      final asked =
          verify(() => repository.applyAudioConfig(captureAny()))
                  .captured
                  .single
              as EngineConfig;
      expect(asked.sampleRate, 96000);
      expect(asked.bufferFrames, 256);
    });

    testWidgets('the loop cap is drafted and applied with the rest', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('audio_max_loop_5')));
      await tester.pumpAndSettle();
      verifyNever(() => repository.applyAudioConfig(any()));
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      final asked =
          verify(() => repository.applyAudioConfig(captureAny()))
                  .captured
                  .single
              as EngineConfig;
      expect(asked.maxLoopFrames, 5 * 60 * 48000);
    });

    testWidgets('Back with a draft asks to apply it, and Cancel keeps it '
        '(SEG-244)', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_buffer_256')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(find.text('Apply your changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('leave_cancel')));
      await tester.pumpAndSettle();
      expect(audio.state.draft, isNotNull);
      verifyNever(() => repository.applyAudioConfig(any()));

      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('leave_save')));
      await tester.pumpAndSettle();
      verify(() => repository.applyAudioConfig(any())).called(1);
    });

    testWidgets('leaving the page drops the draft', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_buffer_256')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(audio.state.draft, isNull);
    });
  });

  // ----------------------------------------------------------- applying

  group('applying (#1270 Part 3a)', () {
    const playingRig = LooperState(
      status: _open,
      tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
    );
    const recordedRig = LooperState(
      status: _open,
      tracks: [Track(state: TrackState.stopped, lengthFrames: 48000)],
    );

    setUp(() {
      when(() => repository.stopTrack(channel: any(named: 'channel')))
          .thenReturn(EngineResult.ok);
    });

    bool focused(Key key) {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return false;
      return find
          .ancestor(
            of: find.byElementPredicate((e) => e == context),
            matching: find.byKey(key),
          )
          .evaluate()
          .isNotEmpty;
    }

    testWidgets('Apply while playing asks first, focus on the answer that '
        'changes nothing, then applies', (tester) async {
      when(() => repository.state).thenReturn(playingRig);
      await pump(tester, looper: playingRig);
      await tester.tap(find.byKey(const Key('device_buffer_256')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();

      final l10n = l10nOf(tester);
      expect(find.text(l10n.audioApplyTitle), findsOneWidget);
      // The sheet lists what changes: only the buffer was touched.
      expect(find.text(l10n.deviceBufferSize), findsWidgets);
      expect(find.text(l10n.audioApplySamples(256)), findsOneWidget);
      // The page's own Longest loop block sits under the sheet.
      expect(
        find.descendant(
          of: find.byKey(const Key('device_confirm_dialog')),
          matching: find.text(l10n.audioApplyLoopRow),
        ),
        findsNothing,
      );
      expect(focused(const Key('device_confirm_cancel')), isTrue);
      verifyNever(() => repository.applyAudioConfig(any()));

      await tester.tap(find.byKey(const Key('device_confirm_confirm')));
      await tester.pumpAndSettle();
      verify(() => repository.stopTrack()).called(1);
      verify(() => repository.applyAudioConfig(any())).called(1);
    });

    testWidgets('locked rate options stay, disabled, and the block says why', (
      tester,
    ) async {
      when(() => repository.state).thenReturn(recordedRig);
      await pump(tester, looper: recordedRig);
      final l10n = l10nOf(tester);
      final handle = tester.ensureSemantics();
      expect(chip(tester, const Key('device_rate_96000')).onTap, isNull);
      expect(find.text(l10n.audioRateLocked), findsOneWidget);
      final node = tester.getSemantics(
        find.byKey(const Key('device_rate_96000')),
      );
      expect(node.label.trim(), l10n.sampleRateKhzLabel(96000));
      handle.dispose();
      await tester.tap(find.byKey(const Key('device_rate_96000')));
      await tester.pumpAndSettle();
      expect(audio.state.draft, isNull);
    });

    testWidgets('a rate the effects do not fit is refused with the reason', (
      tester,
    ) async {
      when(() => repository.fxRoomAt(96000, any())).thenReturn(-1);
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_rate_96000')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      expect(
        find.text(
          l10n.audioEffectsOverBudgetRate(l10n.sampleRateKhzLabel(96000)),
        ),
        findsOneWidget,
      );
      verifyNever(() => repository.applyAudioConfig(any()));
    });

    testWidgets('a buffer the effects do not fit is refused with the reason '
        '(#1529)', (tester) async {
      when(() => repository.fxRoomAt(48000, 32)).thenReturn(-1);
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_buffer_32')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      expect(
        find.text(l10nOf(tester).audioEffectsOverBudgetBuffer(32)),
        findsOneWidget,
      );
      verifyNever(() => repository.applyAudioConfig(any()));
    });

    testWidgets('a device that negotiates another rate says so in the '
        'Sample rate block', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_rate_96000')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      expect(audio.state.phase, ConfigPhase.refused);
      final l10n = l10nOf(tester);
      expect(
        find.text(
          l10n.setupIoRefusedRate(
            'Scarlett 18i20',
            l10n.sampleRateKhzLabel(96000),
            l10n.sampleRateKhzLabel(48000),
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a device that negotiates another buffer says so in the '
        'Buffer size block, whose sizes take the focus (AudioRefused)', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_buffer_64')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      expect(
        find.text(l10n.setupIoRefusedBuffer('Scarlett 18i20', 64, 128)),
        findsOneWidget,
      );
      final ring = find.ancestor(
        of: find.byKey(const Key('device_buffer_64')),
        matching: find.byType(FocusRing),
      );
      expect(Focus.of(tester.element(ring)).hasPrimaryFocus, isTrue);
    });

    testWidgets('a failed open says so', (tester) async {
      when(() => repository.applyAudioConfig(any())).thenReturn(
        const AudioApplyResult(
          status: AudioApplyStatus.failed,
          result: EngineResult.device,
        ),
      );
      await pump(tester);
      await tester.tap(find.byKey(const Key('device_buffer_256')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('device_apply')));
      await tester.pumpAndSettle();
      expect(audio.state.error, AudioSetupError.openDeviceFailed);
      expect(
        find.text(
          l10nOf(tester).failedToOpenDevice(audio.state.errorDetail ?? ''),
        ),
        findsOneWidget,
      );
    });
  });

  // -------------------------------------------------------- the round trip

  group('the round trip', () {
    testWidgets('shows the measured figure, what it does and the dropouts', (
      tester,
    ) async {
      const dropping = LooperState(
        status: EngineStatus(
          isConnected: true,
          deviceName: 'Scarlett 18i20',
          sampleRate: 48000,
          bufferFrames: 128,
          inputChannels: 18,
          outputChannels: 20,
          devicePresent: true,
          latencyState: LatencyState.done,
          measuredLatencyMs: 7.42,
          recordOffsetFrames: 64,
          xrunCount: 3,
        ),
      );
      when(() => repository.state).thenReturn(dropping);
      await pump(tester, looper: dropping);
      final l10n = l10nOf(tester);
      expect(
        find.textContaining(RegExp('^7\\.4.${l10n.setupIoDelayUnit}\$')),
        findsOneWidget,
      );
      expect(
        find.text('${l10n.setupIoDelayNote} ${l10n.setupIoDropouts(3)}'),
        findsOneWidget,
      );
      expect(find.text(l10n.setupIoMeasureAgain), findsOneWidget);
    });

    testWidgets(
      'Measure is disabled with the reason while a draft is pending',
      (tester) async {
        await pump(tester);
        expect(button(tester, const Key('audio_measure')).onTap, isNotNull);
        await tester.tap(find.byKey(const Key('device_buffer_256')));
        await tester.pumpAndSettle();
        expect(button(tester, const Key('audio_measure')).onTap, isNull);
        expect(
          find.textContaining(l10nOf(tester).deviceApplyBeforeMeasuring),
          findsOneWidget,
        );
      },
    );

    testWidgets('a stopped engine: not measured, Measure disabled, '
        'Disconnected', (tester) async {
      when(() => repository.state).thenReturn(const LooperState());
      await pump(tester, looper: const LooperState());
      final l10n = l10nOf(tester);
      expect(find.text(l10n.notMeasured), findsOneWidget);
      expect(find.textContaining(l10n.audioMeasureUnavailable), findsOneWidget);
      expect(find.text(l10n.deviceDisconnected), findsOneWidget);
      expect(button(tester, const Key('audio_measure')).onTap, isNull);
    });

    testWidgets('the loopback measurement reads as measuring, and a failed '
        'one says to measure with a cable (#1541)', (tester) async {
      // A start owes the offset of a profile never measured.
      const owed = LooperState(
        status: EngineStatus(
          isConnected: true,
          deviceName: 'Scarlett 4i4',
          sampleRate: 48000,
          bufferFrames: 32,
          inputChannels: 6,
          outputChannels: 4,
          devicePresent: true,
          excludedInputMask: 1 << 4,
          recordOffsetOwed: true,
        ),
      );
      final measured = Completer<LatencyResult>();
      var live = owed;
      when(() => repository.state).thenAnswer((_) => live);
      // Setting the offset settles it and says so, as the repository does.
      when(() => repository.setRecordOffset(any())).thenAnswer((_) {
        live = const LooperState(
          status: EngineStatus(
            isConnected: true,
            deviceName: 'Scarlett 4i4',
            sampleRate: 48000,
            bufferFrames: 32,
            inputChannels: 6,
            outputChannels: 4,
            devicePresent: true,
            excludedInputMask: 1 << 4,
          ),
        );
        engine.add(live);
        return EngineResult.ok;
      });
      when(() => repository.measureLoopbackLatency())
          .thenAnswer((_) => measured.future);
      when(repository.cancelLatency).thenReturn(null);
      await pump(tester, looper: owed);
      await tester.pump();
      final l10n = l10nOf(tester);

      // The figure and the button.
      expect(find.text(l10n.measuringEllipsis), findsNWidgets(2));
      expect(button(tester, const Key('audio_measure')).onTap, isNull);
      expect(
        tester
            .widget<SetupButton>(find.byKey(const Key('audio_measure_cable')))
            .onTap,
        isNull,
      );

      measured.complete(const LatencyResult(LatencyOutcome.timedOut));
      await tester.pump();
      await tester.pump();

      expect(find.text(l10n.notMeasured), findsOneWidget);
      expect(find.textContaining(l10n.deviceLoopbackFailed), findsOneWidget);
      expect(button(tester, const Key('audio_measure')).onTap, isNotNull);
    });

    testWidgets('while audio is starting neither Measure can be pressed, and '
        'the note says why', (tester) async {
      const starting = LooperState(
        status: EngineStatus(
          isConnected: true,
          deviceName: 'Scarlett 4i4',
          sampleRate: 48000,
          bufferFrames: 32,
          inputChannels: 6,
          outputChannels: 4,
          devicePresent: true,
          excludedInputMask: 1 << 4,
          warmingUp: true,
        ),
      );
      when(() => repository.state).thenReturn(starting);
      await pump(tester, looper: starting);

      expect(button(tester, const Key('audio_measure')).onTap, isNull);
      expect(
        tester
            .widget<SetupButton>(find.byKey(const Key('audio_measure_cable')))
            .onTap,
        isNull,
      );
      expect(
        find.textContaining(l10nOf(tester).audioStartingBanner),
        findsOneWidget,
      );
    });

    testWidgets('an interface with a loopback measures through it, and keeps '
        'the cable as a second button', (tester) async {
      const loopback = LooperState(
        status: EngineStatus(
          isConnected: true,
          deviceName: 'Scarlett 4i4',
          sampleRate: 48000,
          bufferFrames: 32,
          inputChannels: 6,
          outputChannels: 4,
          devicePresent: true,
          excludedInputMask: 1 << 4,
        ),
      );
      final measured = Completer<LatencyResult>();
      when(() => repository.state).thenReturn(loopback);
      when(() => repository.setRecordOffset(any())).thenReturn(EngineResult.ok);
      when(() => repository.measureLoopbackLatency())
          .thenAnswer((_) => measured.future);
      when(repository.cancelLatency).thenReturn(null);
      await pump(tester, looper: loopback);
      final l10n = l10nOf(tester);

      await tester.tap(find.byKey(const Key('audio_measure')));
      await tester.pump();
      // The button's words cross over.
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('cable_test_dialog')), findsNothing);
      expect(find.text(l10n.measuringEllipsis), findsNWidgets(2));
      measured.complete(
        const LatencyResult.done(offsetFrames: 292, latencyMs: 6.08),
      );
      await tester.pumpAndSettle();
      verify(() => repository.setRecordOffset(292)).called(1);
      expect(find.byKey(const Key('cable_test_dialog')), findsNothing);

      await tester.tap(find.byKey(const Key('audio_measure_cable')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.audioCableBodyConverters), findsOneWidget);
    });

    group('the cable test (#1270 Part 3b)', () {
      late Completer<LatencyResult> result;

      setUp(() {
        when(
          () => repository.measureLatency(
            output: any(named: 'output'),
            input: any(named: 'input'),
          ),
          // Made inside the test's zone, where its pumps deliver it.
        ).thenAnswer((_) => (result = Completer<LatencyResult>()).future);
        when(repository.cancelLatency).thenReturn(null);
        when(() => repository.stopTrack(channel: any(named: 'channel')))
            .thenReturn(EngineResult.ok);
      });

      Future<void> open(WidgetTester tester) async {
        await tester.tap(find.byKey(const Key('audio_measure')));
        await tester.pumpAndSettle();
      }

      bool focused(Key key) {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null) return false;
        return find
            .ancestor(
              of: find.byElementPredicate((e) => e == context),
              matching: find.byKey(key),
            )
            .evaluate()
            .isNotEmpty;
      }

      testWidgets('the encoder alone: the output jacks, the input jacks, '
          'Cancel, Start test', (tester) async {
        await pump(tester);
        await open(tester);
        expect(find.byKey(const Key('cable_test_dialog')), findsOneWidget);
        expect(
          find.text(l10nOf(tester).audioCableBodyNoLoopback),
          findsOneWidget,
        );
        expect(focused(const Key('cable_test_output_1')), isTrue);
        for (final key in const [
          Key('cable_test_output_2'),
          Key('cable_test_output_3'),
          Key('cable_test_output_4'),
          Key('cable_test_input_1'),
          Key('cable_test_input_2'),
          Key('cable_test_input_3'),
          Key('cable_test_input_4'),
          Key('cable_test_cancel'),
          Key('cable_test_primary'),
        ]) {
          FocusManager.instance.primaryFocus!.nextFocus();
          await tester.pump();
          expect(focused(key), isTrue, reason: '$key');
        }
      });

      testWidgets('a press picks a jack, a press on the picked one steps past '
          'the four shown; Start test measures it, and DONE closes the sheet', (
        tester,
      ) async {
        await pump(tester);
        await open(tester);
        await tester.tap(find.byKey(const Key('cable_test_output_4')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('cable_test_output_4')));
        await tester.pump();
        // Out 5 is chosen, so the row shows Out 5 to Out 8.
        expect(find.byKey(const Key('cable_test_output_1')), findsNothing);
        await tester.pump();
        // The encoder follows the step onto Out 5, not into nothing.
        expect(focused(const Key('cable_test_output_5')), isTrue);
        expect(find.byKey(const Key('cable_test_output_8')), findsOneWidget);
        expect(
          find.text(l10nOf(tester).audioCableNote('Out 5')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('cable_test_input_2')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('cable_test_start')));
        await tester.pump();

        // The repository counts jacks from 0.
        verify(() => repository.measureLatency(output: 4, input: 1)).called(1);
        expect(find.byKey(const Key('cable_test_measuring')), findsOneWidget);
        result.complete(
          const LatencyResult.done(offsetFrames: 240, latencyMs: 5),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('cable_test_dialog')), findsNothing);
      });

      testWidgets('a route pushed over the dialog survives its closing', (
        tester,
      ) async {
        await pump(tester);
        await open(tester);
        await tester.tap(find.byKey(const Key('cable_test_start')));
        await tester.pump();
        showDialog<void>(
          context: tester.element(find.byKey(const Key('cable_test_dialog'))),
          builder: (_) => const Text('power', key: Key('over_the_dialog')),
        );
        await tester.pumpAndSettle();
        result.complete(
          const LatencyResult.done(offsetFrames: 240, latencyMs: 5),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('cable_test_dialog')), findsNothing);
        expect(find.byKey(const Key('over_the_dialog')), findsOneWidget);
      });

      testWidgets('the note says playback stops while it plays', (
        tester,
      ) async {
        const playingRig = LooperState(
          status: _open,
          tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        );
        when(() => repository.state).thenReturn(playingRig);
        await pump(tester, looper: playingRig);
        await open(tester);
        expect(
          find.text(l10nOf(tester).audioCableNoteStops('Out 1')),
          findsOneWidget,
        );
      });

      testWidgets('no return keeps the sheet open, at its size, with Retry', (
        tester,
      ) async {
        await pump(tester);
        await open(tester);
        final sheet = find.byKey(const Key('cable_test_dialog'));
        final size = tester.getSize(sheet);
        await tester.tap(find.byKey(const Key('cable_test_start')));
        await tester.pump();
        result.complete(const LatencyResult(LatencyOutcome.noReturn));
        await tester.pumpAndSettle();
        final l10n = l10nOf(tester);
        expect(find.byKey(const Key('cable_test_dialog')), findsOneWidget);
        expect(find.text(l10n.audioCableNoReturn), findsOneWidget);
        expect(find.text(l10n.audioCableRetry), findsOneWidget);
        expect(find.byKey(const Key('cable_test_retry')), findsOneWidget);
        // One size while the player tries again: the note's two lines are
        // kept, and the button's swap does not change the height.
        expect(tester.getSize(sheet), size);
      });

      testWidgets('leaving the page cancels a run', (tester) async {
        await pump(tester);
        await open(tester);
        await tester.tap(find.byKey(const Key('cable_test_start')));
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        verify(repository.cancelLatency).called(1);
        result.complete(const LatencyResult(LatencyOutcome.cancelled));
      });
    });
  });
}
