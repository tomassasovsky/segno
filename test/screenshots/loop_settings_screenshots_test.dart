@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/track_transport_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/loop_settings/loop_timing_blocks.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/mock_decay_playback_settings.dart';
import '../helpers/standard_palettes.dart';
import '../helpers/test_log.dart';
import '../helpers/text_fit.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

/// Three takes in Song mode at 120 BPM, track 1 with its own timing and
/// decay, as the pen's per-track examples draw.
const _rig = LooperState(
  tracks: [
    Track(state: TrackState.playing, lengthFrames: 96000),
    Track(
      channel: 1,
      state: TrackState.playing,
      lengthFrames: 96000,
      lengthPresetOverride: 8,
      recordTimingOverride: RecordTiming.quarter,
      overdubDecayOverride: 25,
      oneShotOverride: true,
    ),
    Track(channel: 2),
    Track(channel: 3),
  ],
  transport: TransportState(
    deviceRunning: true,
    tempoBpm: 84,
    tempoSource: TempoSource.manual,
    masterLengthFrames: 96000,
    looperMode: LooperMode.song,
    currentBeat: 1,
  ),
);

void main() {
  late TempoSettings tempoOwner;
  late NoticesCubit notices;

  setUpAll(() async {
    registerFallbackValue(<int>{});
    registerFallbackValue(const LooperRecordPressed(0));
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.bar);
    registerFallbackValue(ClickMode.off);
    registerFallbackValue(RecordStartEditKind.restore);
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late SettingsRepository settings;
  late int confirmedLength;
  late Map<int, int> confirmedTrackLengths;
  late LooperMode confirmedMode;
  late RecordTiming confirmedTiming;
  late GridDivision confirmedDivision;
  late Map<int, RecordTiming> confirmedTrackTiming;
  late ClickMode confirmedClickMode;
  late int confirmedCountIn;
  late bool confirmedSoundStart;
  late bool recordStartCaptureLocked;
  late bool recordStartRecoveryRequired;

  setUp(() {
    notices = NoticesCubit();
    addTearDown(notices.close);
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    confirmedLength = 0;
    confirmedTrackLengths = {1: 8};
    confirmedMode = LooperMode.song;
    confirmedTiming = RecordTiming.immediately;
    confirmedDivision = GridDivision.bar;
    confirmedTrackTiming = {1: RecordTiming.quarter};
    confirmedClickMode = ClickMode.off;
    confirmedCountIn = 1;
    confirmedSoundStart = false;
    recordStartCaptureLocked = false;
    recordStartRecoveryRequired = false;
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.timingTrackGate(channel: any(named: 'channel')))
        .thenReturn(LooperModeGate.open);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.laneCount(any())).thenAnswer((call) {
      final channel = call.positionalArguments.first as int;
      return repository.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.lanes
              .length ??
          0;
    });
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.lengthRecoveryRequired).thenReturn(false);
    when(() => repository.lengthSettingsSettled).thenReturn(true);
    when(() => repository.recordLengthCaptureLocked).thenReturn(false);
    when(() => repository.trackLengthPresetOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackLengths));
    when(() => repository.lengthRestartIntent).thenAnswer(
      (_) => (
        defaultBars: confirmedLength,
        trackOverrides: Map<int, int>.unmodifiable(confirmedTrackLengths),
        mode: confirmedMode,
      ),
    );
    when(
      () => repository.setLengthSettings(
        defaultBars: any(named: 'defaultBars'),
        overrides: any(named: 'overrides'),
        released: any(named: 'released'),
        mode: any(named: 'mode'),
      ),
    ).thenAnswer((call) {
      confirmedLength = call.namedArguments[#defaultBars] as int;
      confirmedTrackLengths = Map.of(
        call.namedArguments[#overrides] as Map<int, int>,
      );
      confirmedMode =
          call.namedArguments[#mode] as LooperMode? ?? confirmedMode;
      return EngineResult.ok;
    });
    when(() => repository.recordTimingSettingsSettled).thenReturn(true);
    when(() => repository.recordTimingRecoveryRequired).thenReturn(false);
    when(() => repository.recordTimingCaptureLocked).thenReturn(false);
    when(() => repository.defaultRecordTiming)
        .thenAnswer((_) => confirmedTiming);
    when(() => repository.trackRecordTimingOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackTiming));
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
      confirmedDivision =
          call.namedArguments[#rememberedDivision] as GridDivision;
      confirmedTrackTiming = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, RecordTiming>,
      );
      return EngineResult.ok;
    });
    when(() => repository.sessionTransport).thenAnswer(
      (_) => TransportState(
        defaultLengthPresetBars: confirmedLength,
        looperMode: confirmedMode,
        recordTiming: confirmedTiming,
        quantizeDiv: confirmedDivision,
        clickMode: confirmedClickMode,
        countInBars: confirmedCountIn,
        autoRecord: confirmedSoundStart,
      ),
    );
    when(() => repository.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickModeSettled).thenReturn(true);
    when(() => repository.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordStartSettingsSettled).thenReturn(true);
    when(() => repository.recordStartRecoveryRequired)
        .thenAnswer((_) => recordStartRecoveryRequired);
    when(() => repository.recordStartCaptureLocked)
        .thenAnswer((_) => recordStartCaptureLocked);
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
    when(() => repository.clickModeRecoveryRequired).thenReturn(false);
    when(() => repository.clickModeCaptureLocked).thenReturn(false);
    when(() => repository.clickModeRestartIntent)
        .thenAnswer((_) => confirmedClickMode);
    when(() => repository.clickVolumeSettled).thenReturn(true);
    when(() => repository.clickVolumeRecoveryRequired).thenReturn(false);
    when(() => repository.settleClickMode())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.setClickMode(any())).thenAnswer((call) {
      confirmedClickMode = call.positionalArguments.single as ClickMode;
      return EngineResult.ok;
    });
    when(() => repository.settleLengthSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.looperModeBlock(any()))
        .thenReturn(const LooperModeBlock(LooperModeGate.open));
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.rigReplaced)
        .thenAnswer((_) => const Stream<void>.empty());
    when(() => repository.state).thenReturn(_rig);
    for (final stub in <void Function()>[
      () => when(() => repository.setTempo(any())).thenReturn(EngineResult.ok),
      () => when(repository.tapTempo).thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setTimeSignature(any(), any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setSyncTempo(on: any(named: 'on')))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setClickOutput(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setClickVolume(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setRecDub(enabled: any(named: 'enabled')))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setTakeSnap(enabled: any(named: 'enabled')))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setRhythmTracks(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setDefaultLengthPreset(any()))
              .thenAnswer((call) {
                confirmedLength = call.positionalArguments.single as int;
                return EngineResult.ok;
              }),
      () =>
          when(() => repository.setRecordTiming(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setOverdubDecay(any()))
              .thenReturn(EngineResult.ok),
      () => when(
        () => repository.setOneShotSnapshot(
          defaultOneShot: any(named: 'defaultOneShot'),
          trackOverrides: any(named: 'trackOverrides'),
          released: any(named: 'released'),
        ),
      ).thenReturn(EngineResult.ok),
    ]) {
      stub();
    }
  });

  Future<void> pump(
    WidgetTester tester, {
    required LoopSettingsTab page,
    LooperState state = _rig,
    Stream<LooperState> states = const Stream<LooperState>.empty(),
    Future<void> Function(TempoSettings tempo, RecordSettings options)? prepare,
    InheritSnapshot<bool>? followTempo,
    InheritSnapshot<PitchMode>? pitchMode,
    InheritSnapshot<LoopQuantize>? loopQuantize,
    Locale? locale,
    bool sheet = false,
    bool largeText = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    recordStartCaptureLocked = state.tracks.any((track) => track.isCapturing);
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, states, initialState: state);
    // The Click checkpoint and its initial writer must share testWidgets' zone.
    final store = FakeKeyValueStore()
      ..values['looper.mode'] = LooperMode.song.code
      ..values['tempo.length_preset.1'] = 8
      ..values['track_record_timing.1'] = RecordTiming.quarter.index;
    settings = SettingsRepository(store: store);
    tempoOwner = TempoSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final closeTempoOwner = tempoOwner.close;
    addTearDown(() => unawaited(closeTempoOwner()));
    final tempo = TempoCubit(settings: tempoOwner);
    final options = RecordSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final playback = MockDecayPlaybackSettings(
      snapshot: DecaySnapshot(defaultPercent: 0, trackOverrides: const {1: 25}),
      oneShot: OneShotSnapshot(
        defaultOneShot: false,
        trackOverrides: const {1: true},
      ),
      followTempo:
          followTempo ??
          InheritSnapshot(defaultValue: true, trackOverrides: const {}),
      pitchMode:
          pitchMode ??
          InheritSnapshot(
            defaultValue: PitchMode.unchanged,
            trackOverrides: const {},
          ),
      loopQuantize:
          loopQuantize ??
          InheritSnapshot(
            defaultValue: LoopQuantize.off,
            trackOverrides: const {},
          ),
    );
    addTearDown(playback.close);
    final transport = TrackTransportSettings(settings: settings);
    addTearDown(() => unawaited(transport.close()));
    final timingOwner = RecordTimingSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    addTearDown(() => unawaited(timingOwner.close()));
    final timing = RecordTimingCubit(settings: timingOwner);
    final tracks = TracksCubit(settings: settings);
    final closeRecordOwner = options.close;
    addTearDown(() => unawaited(closeRecordOwner()));
    for (final cubit in <BlocBase<Object?>>[tempo, timing, tracks]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    await tempo.setTempo(84);
    await tempoOwner.recordStartOwner.load();
    await tempoOwner.clickModeOwner.load();
    expect(tempo.state.clickModeSnapshot?.mode, ClickMode.recFirst);
    await options.load();
    await timingOwner.load();
    expect(options.state.recordLengthReady, isTrue);
    expect(timing.state.recordTimingReady, isTrue);
    await prepare?.call(tempoOwner, options);
    // The cubits sit over the app, as the console's do, so the page's
    // sheets (routes of their own) read them too.
    await tester.pumpWidget(
      RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider.value(value: tempo),
            BlocProvider(create: (_) => RecordOptionsCubit(settings: options)),
            BlocProvider<PlaybackOptionsCubit>(
              create: (_) => PlaybackOptionsCubit(settings: playback),
            ),
            BlocProvider(
              create: (_) => TrackTransportCubit(settings: transport),
            ),
            BlocProvider.value(value: timing),
            BlocProvider.value(value: tracks),
          ],
          child: textSized(
            large: largeText,
            MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => BlocProvider.value(
                value: notices,
                child: sheet ? SetupSheetPage(child: child!) : child,
              ),
              theme: ThemeData(
                fontFamily: SurfaceTheme.displayFont,
                splashFactory: NoSplash.splashFactory,
                extensions: [
                  ...standardPalettes,
                  SurfaceTheme.dark,
                  SpacingTheme.standard,
                  NoticeTheme.standard,
                  // The tempo keypad's Cancel is a console tap target.
                  routingGraphThemeFromSurface(SurfaceTheme.dark),
                ],
              ),
              home: LoopSettingsPage(initial: page),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The whole screen: the page and any sheet over it.
  final screen = find.byType(Navigator);

  // The ? after a setting's title, and its bubble (SEG-290).
  for (final (suffix, locale, large) in const [
    ('', Locale('en'), false),
    ('_es', Locale('es'), false),
    ('_es_large', Locale('es'), true),
    ('_large', Locale('en'), true),
  ]) {
    testWidgets('explained$suffix', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        largeText: large,
        prepare: (_, options) => options.setDefaultLengthBars(4),
      );
      final l10n = lookupAppLocalizations(locale);
      for (final (name, title) in [
        ('layers', l10n.setupLoopLayersTitle),
        ('click', l10n.setupLoopClickTitle),
        ('second', l10n.setupLoopSecondTitle),
        ('length', l10n.setupLoopLengthTitle),
        ('bars', l10n.setupLoopTempoToolsTitle),
        ('track_start', l10n.setupTrackStartTitle),
        ('track_stop', l10n.setupTrackStopTitle),
        ('stop_in_tracks', l10n.setupStopInTracksTitle),
        ('quantize', l10n.loopQuantizeTitle),
      ]) {
        final mark = find.byKey(Key('explain_$title'));
        await tester.ensureVisible(mark);
        await tester.pumpAndSettle();
        await tester.tap(mark);
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_explain_$name$suffix.png'),
        );
        await tester.tapAt(const Offset(960, 20));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('explain_bubble')), findsNothing);
      }
    }, skip: !rendersScreenshots);
  }

  // Rhythm tracks (SEG-203), over the Timing source, in Band.
  for (final locale in const [Locale('en'), Locale('es')]) {
    final suffix = locale.languageCode == 'en' ? '' : '_es';
    testWidgets('rhythm tracks $locale', (tester) async {
      when(() => repository.timingTrackGate(channel: any(named: 'channel')))
          .thenReturn(LooperModeGate.playing);
      await pump(
        tester,
        page: LoopSettingsTab.mode,
        locale: locale,
        state: LooperState(
          tracks: [
            const Track(lengthFrames: 384000, state: TrackState.playing),
            const Track(
              channel: 1,
              lengthFrames: 768000,
              state: TrackState.playing,
            ),
            const Track(
              channel: 2,
              lengthFrames: 384000,
              state: TrackState.playing,
            ),
            for (var i = 3; i < 8; i++) Track(channel: i),
          ],
          transport: const TransportState(
            deviceRunning: true,
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            masterLengthFrames: 384000,
            loopBars: 4,
            loopBeats: 16,
            looperMode: LooperMode.band,
            primaryTrack: 2,
            primaryDesignation: 2,
            rhythmTracks: {0, 1},
          ),
          status: const EngineStatus(sampleRate: 48000),
        ),
      );
      await Scrollable.ensureVisible(
        tester.element(find.byType(LoopRhythmTracksBlock)),
      );
      await tester.pumpAndSettle();
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_rhythm_tracks$suffix.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // Timing source (SEG-94): the list, what a take in progress does to it, and
  // the question while loops play.
  group('Timing source', () {
    LooperState rig({TrackState last = TrackState.playing}) => LooperState(
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 384000),
        const Track(
          channel: 1,
          state: TrackState.playing,
          lengthFrames: 192000,
        ),
        const Track(
          channel: 2,
          state: TrackState.playing,
          lengthFrames: 768000,
        ),
        Track(channel: 3, state: last, lengthFrames: 384000),
        for (var i = 4; i < 8; i++) Track(channel: i),
      ],
      transport: const TransportState(
        deviceRunning: true,
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        masterLengthFrames: 384000,
        loopBars: 4,
        loopBeats: 16,
        looperMode: LooperMode.sync,
        primaryTrack: 0,
        primaryDesignation: 0,
      ),
      status: const EngineStatus(sampleRate: 48000),
    );

    void gates(LooperModeGate gate, {LooperModeGate? second}) {
      when(() => repository.timingTrackGate(channel: any(named: 'channel')))
          .thenReturn(gate);
      when(() => repository.timingTrackGate(channel: 1))
          .thenReturn(second ?? gate);
    }

    for (final locale in const [Locale('en'), Locale('es')]) {
      final suffix = locale.languageCode == 'en' ? '' : '_es';
      testWidgets('the list and the question $locale', (tester) async {
        gates(LooperModeGate.playing, second: LooperModeGate.spans);
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: rig(),
          locale: locale,
        );
        await tester.ensureVisible(
          find.byKey(const Key('loop_timing_track_2')),
        );
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_timing_source$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_timing_track_2')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_timing_switch$suffix.png'),
        );
      }, skip: !rendersScreenshots);
    }

    testWidgets('a take in progress', (tester) async {
      gates(LooperModeGate.capturing);
      await pump(
        tester,
        page: LoopSettingsTab.mode,
        state: rig(last: TrackState.overdubbing),
      );
      await tester.ensureVisible(find.byKey(const Key('loop_timing_track_2')));
      await tester.pumpAndSettle();
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_timing_take.png'),
      );
    }, skip: !rendersScreenshots);
  });

  // Loop mode (SEG-195, SEG-158): a refused card drawn as refused, the sheet
  // that asks for each cause, and the line after a switch.
  group('Loop mode', () {
    // Tracks 1 and 2 hold four bars and track 3 three, at 120 BPM.
    LooperState takes({
      Track third = const Track(
        channel: 2,
        state: TrackState.playing,
        lengthFrames: 288000,
      ),
      LooperMode mode = LooperMode.song,
    }) => LooperState(
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 384000),
        const Track(
          channel: 1,
          state: TrackState.playing,
          lengthFrames: 384000,
        ),
        third,
        const Track(channel: 3),
      ],
      transport: TransportState(
        deviceRunning: true,
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        looperMode: mode,
      ),
      status: const EngineStatus(sampleRate: 48000),
    );

    void blocked(LooperMode mode, LooperModeBlock block) {
      when(() => repository.looperModeBlock(mode)).thenReturn(block);
      when(() => repository.clearLooperModeBlock(mode)).thenAnswer((_) {
        when(() => repository.looperModeBlock(mode))
            .thenReturn(const LooperModeBlock(LooperModeGate.open));
        return block;
      });
    }

    for (final locale in const [Locale('en'), Locale('es')]) {
      final suffix = locale.languageCode == 'en' ? '' : '_es';
      testWidgets('refused cards, and lengths that do not fit $locale', (
        tester,
      ) async {
        blocked(
          LooperMode.multi,
          const LooperModeBlock(LooperModeGate.spans, channels: [2]),
        );
        blocked(
          LooperMode.sync,
          const LooperModeBlock(LooperModeGate.spans, channels: [2]),
        );
        final states = StreamController<LooperState>.broadcast();
        addTearDown(states.close);
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: takes(),
          states: states.stream,
          locale: locale,
        );
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_mode$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_mode_multi')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_mode_lengths$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
        await tester.pumpAndSettle();
        states.add(
          takes(third: const Track(channel: 2), mode: LooperMode.multi),
        );
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_mode_switched$suffix.png'),
        );
      }, skip: !rendersScreenshots);

      testWidgets('a take in progress, and the switch waiting for it '
          '$locale', (tester) async {
        const take = LooperModeBlock(LooperModeGate.capturing, channels: [2]);
        when(() => repository.looperModeBlock(any())).thenReturn(take);
        when(() => repository.clearLooperModeBlock(any())).thenReturn(take);
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: takes(
            third: const Track(channel: 2, state: TrackState.recording),
          ),
          locale: locale,
        );
        await tester.tap(find.byKey(const Key('loop_mode_band')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_mode_take$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile(
            'goldens/loop_settings_mode_take_finishing$suffix.png',
          ),
        );
      }, skip: !rendersScreenshots);

      testWidgets('a queued action $locale', (tester) async {
        when(() => repository.looperModeBlock(any())).thenReturn(
          const LooperModeBlock(LooperModeGate.queued, channels: [2]),
        );
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: takes(
            third: const Track(
              channel: 2,
              pending: true,
              pendingTrigger: ArmTrigger.grid,
            ),
          ),
          locale: locale,
        );
        await tester.tap(find.byKey(const Key('loop_mode_free')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_mode_queued$suffix.png'),
        );
      }, skip: !rendersScreenshots);

      testWidgets('playing loops ask in the sheet $locale', (tester) async {
        when(() => repository.looperModeBlock(any()))
            .thenReturn(const LooperModeBlock(LooperModeGate.playing));
        await pump(tester, page: LoopSettingsTab.mode, locale: locale);
        await tester.tap(find.byKey(const Key('loop_mode_free')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_mode_stop$suffix.png'),
        );
      }, skip: !rendersScreenshots);
    }

    // Appearance › Setup opens as › Sheet: the page at full size in the
    // sheet, its body scrolling.
    testWidgets('in the Setup sheet', (tester) async {
      await pump(tester, page: LoopSettingsTab.mode, sheet: true);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_sheet_loop.png'),
      );
    }, skip: !rendersScreenshots);

    // A track's page has one screen of blocks, in the sheet too.
    for (final (suffix, locale, large) in const [
      ('', Locale('en'), false),
      ('_es_large', Locale('es'), true),
    ]) {
      testWidgets("a track's page in the Setup sheet$suffix", (tester) async {
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          sheet: true,
          locale: locale,
          largeText: large,
        );
        await tester.ensureVisible(find.byKey(const Key('loop_scope_track_1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('loop_scope_track_1')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/settings_sheet_loop_track$suffix.png'),
        );
      }, skip: !rendersScreenshots);
    }

    testWidgets('eight tracks, four of them to clear', (tester) async {
      when(() => repository.looperModeBlock(LooperMode.multi)).thenReturn(
        const LooperModeBlock(LooperModeGate.spans, channels: [1, 3, 5, 7]),
      );
      await pump(
        tester,
        page: LoopSettingsTab.mode,
        state: LooperState(
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(
                channel: channel,
                state: TrackState.stopped,
                lengthFrames: channel.isEven ? 384000 : 288000,
              ),
          ],
          transport: const TransportState(
            deviceRunning: true,
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            looperMode: LooperMode.free,
          ),
          status: const EngineStatus(sampleRate: 48000),
        ),
      );
      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_mode_lengths_eight.png'),
      );
    }, skip: !rendersScreenshots);
  });

  // The SetupLoop board in English and Spanish: a set 4-bar first loop and
  // new takes on the next bar, as the board draws it; then the blocks the
  // board does not draw, a scroll down; then locked while a take records.
  for (final locale in const [Locale('en'), Locale('es')]) {
    final suffix = locale.languageCode == 'en' ? '' : '_es';
    testWidgets('the board $locale', (tester) async {
      confirmedTiming = RecordTiming.bar;
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        prepare: (_, options) => options.setDefaultLengthBars(4),
      );
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings$suffix.png'),
      );
      await tester.drag(
        find.byKey(const Key('loop_length_auto')),
        const Offset(0, -700),
      );
      await tester.pumpAndSettle();
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_more$suffix.png'),
      );
    }, skip: !rendersScreenshots);

    // The SetupLoopDetect boards: on, off, and locked, a scroll down.
    testWidgets('Auto loop detection $locale', (tester) async {
      Future<void> shoot(String name) async {
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_detect$name$suffix.png'),
        );
      }

      Future<void> scroll() => tester.drag(
        find.byKey(const Key('loop_length_auto')),
        const Offset(0, -2000),
      );
      await pump(tester, page: LoopSettingsTab.recording, locale: locale);
      await scroll();
      await shoot('');
      await tester.tap(find.byKey(const Key('loop_detection_off')));
      await shoot('_off');
      await tester.pumpWidget(const SizedBox.shrink());
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        state: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 10)],
          transport: TransportState(deviceRunning: true, tempoBpm: 84),
        ),
      );
      await scroll();
      await shoot('_locked');
      // The console's eight tracks, whose buttons are the narrowest.
      await tester.pumpWidget(const SizedBox.shrink());
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        state: LooperState(
          tracks: [
            ..._rig.tracks,
            for (var i = 4; i < 8; i++) Track(channel: i),
          ],
          transport: _rig.transport,
        ),
      );
      await scroll();
      await shoot('_eight');
    }, skip: !rendersScreenshots);

    for (final (size, large) in const [('', false), ('_large', true)]) {
      testWidgets('an exact tempo $locale$size (SEG-146)', (tester) async {
        await pump(
          tester,
          page: LoopSettingsTab.tempo,
          locale: locale,
          largeText: large,
          state: const LooperState(
            tracks: [Track(state: TrackState.playing, lengthFrames: 96000)],
            tempoFollow: TempoFollowState.retimes,
            transport: TransportState(
              deviceRunning: true,
              tempoBpm: 128.47,
              tempoSource: TempoSource.manual,
            ),
          ),
        );
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_exact$suffix$size.png'),
        );
        await tester.ensureVisible(find.byKey(const Key('loop_tempo_clear')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_exact_more$suffix$size.png'),
        );
      }, skip: !rendersScreenshots);
    }

    testWidgets("another device's tempo $locale", (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.tempo,
        locale: locale,
        state: const LooperState(
          tracks: [Track(state: TrackState.playing, lengthFrames: 96000)],
          transport: TransportState(
            deviceRunning: true,
            tempoBpm: 124,
            tempoSource: TempoSource.external,
            clock: ClockStatus(state: ClockState.synced, bpm: 124),
          ),
        ),
      );
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_clock$suffix.png'),
      );
      await tester.ensureVisible(find.byKey(const Key('loop_tempo_clear')));
      await tester.pumpAndSettle();
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_clock_more$suffix.png'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('locked while a take records $locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        state: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 10)],
          transport: TransportState(deviceRunning: true, tempoBpm: 84),
        ),
      );
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_locked$suffix.png'),
      );
    }, skip: !rendersScreenshots);

    // Track 2 keeps its own length, timing, decay, playback and pitch.
    testWidgets('a track of its own $locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.playback,
        locale: locale,
        pitchMode: InheritSnapshot(
          defaultValue: PitchMode.unchanged,
          trackOverrides: const {1: PitchMode.followsSpeed},
        ),
      );
      await tester.ensureVisible(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_track$suffix.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('a track that keeps its recorded speed', (tester) async {
    await pump(
      tester,
      page: LoopSettingsTab.playback,
      followTempo: InheritSnapshot(
        defaultValue: true,
        trackOverrides: const {1: false},
      ),
    );
    await tester.ensureVisible(find.byKey(const Key('loop_scope_track_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('loop_scope_track_1')));
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/loop_settings_track_recorded_speed.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Author recording-start Sound and recovery captures', (
    tester,
  ) async {
    await pump(
      tester,
      page: LoopSettingsTab.recording,
      prepare: (tempo, _) async {
        expect(
          (await tempoOwner.recordStartControl.setCountInBars(0)).isOk,
          isTrue,
        );
      },
    );
    await expectLater(
      screen,
      matchesGoldenFile('goldens/recording_pedal_off.png'),
    );
    expect(
      (await tempoOwner.recordStartControl.setSoundStart(enabled: true)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/recording_sound_on.png'),
    );
    recordStartRecoveryRequired = true;
    expect(
      (await tempoOwner.recordStartControl.setCountInBars(0)).isOk,
      isFalse,
    );
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/recording_sound_recovery.png'),
    );
  }, skip: !rendersScreenshots);

  // Quantize (SEG-306): for every track and for one, with a beat to snap to,
  // while a loop is prepared, and dimmed with its reason.
  for (final (suffix, locale, large) in const [
    ('', Locale('en'), false),
    ('_es', Locale('es'), false),
    ('_large', Locale('en'), true),
    ('_es_large', Locale('es'), true),
  ]) {
    for (final (name, mode, syncTempo, note, state) in const [
      (
        'on',
        LooperMode.multi,
        true,
        LoopQuantizeNote.eighth,
        LoopQuantizeState.corrected,
      ),
      (
        'preparing',
        LooperMode.multi,
        true,
        LoopQuantizeNote.sixteenthTriplet,
        LoopQuantizeState.preparing,
      ),
      (
        'free',
        LooperMode.free,
        true,
        LoopQuantizeNote.eighth,
        LoopQuantizeState.asPlayed,
      ),
      (
        'no_sync',
        LooperMode.multi,
        false,
        LoopQuantizeNote.eighth,
        LoopQuantizeState.asPlayed,
      ),
    ]) {
      testWidgets('Quantize $name$suffix', (tester) async {
        final own = LoopQuantize(note, amount: 70);
        await pump(
          tester,
          page: LoopSettingsTab.playback,
          locale: locale,
          largeText: large,
          loopQuantize: InheritSnapshot(
            defaultValue: LoopQuantize(note),
            trackOverrides: {1: own},
          ),
          state: LooperState(
            tracks: [
              for (var i = 0; i < 4; i++)
                Track(
                  channel: i,
                  state: TrackState.playing,
                  lengthFrames: 384000,
                  loopQuantizeOverride: i == 1 ? own : null,
                  loopQuantizeState: state,
                ),
            ],
            transport: TransportState(
              deviceRunning: true,
              tempoBpm: 120,
              tempoSource: TempoSource.manual,
              masterLengthFrames: 384000,
              looperMode: mode,
              syncTempo: syncTempo,
            ),
          ),
        );
        await tester.ensureVisible(find.byKey(const Key('loop_scope_track_1')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_quantize_$name$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_scope_track_1')));
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile(
            'goldens/loop_settings_quantize_${name}_track$suffix.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }
  }

  // SEG-293: a tempo the loops cannot follow, said by the Tempo block.
  for (final locale in const [Locale('en'), Locale('es')]) {
    final suffix = locale.languageCode == 'en' ? '' : '_es';
    testWidgets('a tempo too slow for the loops $locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.tempo,
        locale: locale,
        state: LooperState(
          tracks: _rig.tracks,
          transport: _rig.transport,
          tempoFollow: TempoFollowState.retimes,
        ),
      );
      notices.show(
        Notice(
          id: AppNoticeId.tempoRefused,
          tone: NoticeTone.warning,
          title: tempoRefusalReason(EngineResult.capacity),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.textContaining(lookupAppLocalizations(locale).loopTempoTooSlow),
        findsNWidgets(2),
      );
      await expectLater(
        screen,
        matchesGoldenFile('goldens/loop_settings_tempo_too_slow$suffix.png'),
      );
      notices.clear(AppNoticeId.tempoRefused);
    }, skip: !rendersScreenshots);
  }

  // SEG-144: the Tempo block and the slider while the tempo is locked, and
  // while a new tempo retimes the loops.
  for (final (name, follow) in const [
    ('locked', TempoFollowState.noGrid),
    ('retimes', TempoFollowState.retimes),
    // Loops from before any tempo was set (SEG-278).
    ('first', TempoFollowState.free),
  ]) {
    for (final locale in const [Locale('en'), Locale('es')]) {
      final suffix = locale.languageCode == 'en' ? '' : '_es';
      testWidgets('the tempo lock, $name $locale', (tester) async {
        await pump(
          tester,
          page: LoopSettingsTab.tempo,
          locale: locale,
          state: LooperState(
            tracks: _rig.tracks,
            transport: _rig.transport,
            tempoFollow: follow,
          ),
        );
        await expectLater(
          screen,
          matchesGoldenFile('goldens/loop_settings_tempo_$name$suffix.png'),
        );
        await tester.drag(
          find.byKey(const Key('loop_length_auto')),
          const Offset(0, -700),
        );
        await tester.pumpAndSettle();
        await expectLater(
          screen,
          matchesGoldenFile(
            'goldens/loop_settings_tempo_${name}_slider$suffix.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }
  }

  testWidgets('the time signature sheet', (tester) async {
    await pump(tester, page: LoopSettingsTab.tempo);
    expect(confirmedClickMode, ClickMode.recFirst);
    await tester.tap(find.byKey(const Key('loop_tempo_signature')));
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/loop_settings_signature.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Tempo keypad, and an entry out of range (#1653)', (
    tester,
  ) async {
    await pump(tester, page: LoopSettingsTab.tempo);
    await tester.tap(find.byKey(const Key('loop_tempo_entry')));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const Key('tempo_entry_sheet'));
    Future<void> type(String keys) async {
      for (final key in keys.split('')) {
        await tester.tap(find.descendant(of: sheet, matching: find.text(key)));
        await tester.pump();
      }
    }

    await type('128.5');
    await expectLater(
      screen,
      matchesGoldenFile('goldens/loop_settings_tempo_keypad.png'),
    );
    await tester.tap(
      find.descendant(
        of: sheet,
        matching: find.byKey(const Key('keyboard_backspace')),
      ),
    );
    await tester.pump();
    await type('5');
    await tester.tap(find.descendant(of: sheet, matching: find.text('Set')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tempo_entry_error')), findsNothing);
    await tester.tap(find.byKey(const Key('loop_tempo_entry')));
    await tester.pumpAndSettle();
    await type('350');
    await tester.tap(find.descendant(of: sheet, matching: find.text('Set')));
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/loop_settings_tempo_keypad_range.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Author Count-in Off and 2-bar captures', (tester) async {
    await pump(tester, page: LoopSettingsTab.tempo);
    expect(
      (await tempoOwner.recordStartControl.setCountInBars(0)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/tempo_count_in_off.png'),
    );
    expect(
      (await tempoOwner.recordStartControl.setCountInBars(2)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/tempo_count_in_2.png'),
    );
    expect(
      (await tempoOwner.recordStartControl.setSoundStart(enabled: true)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      screen,
      matchesGoldenFile('goldens/tempo_count_in_sound.png'),
    );
  }, skip: !rendersScreenshots);
}
