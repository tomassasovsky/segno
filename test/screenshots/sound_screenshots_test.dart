@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

class _MockBackingMixCubit extends MockCubit<BackingMixState>
    implements BackingMixCubit;

BuiltInEffect _fx(
  String slot,
  TrackEffectType type, {
  bool enabled = true,
  FxPlacement placement = FxPlacement.post,
}) => BuiltInEffect(
  type: type,
  slotId: slot,
  enabled: enabled,
  placement: placement,
);

/// The Sound board's rig: a guitar on input 1, a mic on 2, a synth on the
/// pair 3–4; four tracks in bank A, two of them with effects; two outputs.
final _rig = LooperState(
  tracks: [
    Track(
      state: TrackState.playing,
      lengthFrames: 48000,
      lanes: const [Lane(inputChannel: 0, lengthFrames: 48000)],
      effects: [_fx('t1', TrackEffectType.drive)],
    ),
    Track(
      channel: 1,
      state: TrackState.overdubbing,
      lengthFrames: 48000,
      lanes: const [
        Lane(inputChannel: 2, lengthFrames: 48000, outputMask: 0xF),
      ],
      effects: [
        _fx('d1', TrackEffectType.delay),
        _fx('d2', TrackEffectType.reverb),
      ],
    ),
    const Track(channel: 2, lanes: [Lane(inputChannel: 1)]),
    const Track(
      channel: 3,
      state: TrackState.playing,
      lengthFrames: 48000,
      muted: true,
      lanes: [Lane(inputChannel: 1, lengthFrames: 48000)],
    ),
  ],
  inputSetup: InputSetup(pairs: const {2: 0}),
  status: const EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: 4,
    outputChannels: 4,
  ),
  outputBusCount: 2,
  transport: const TransportState(tempoBpm: 84),
);

const _meters = MeterLevels(
  inputPeaks: [0.5, 0.2, 0.35, 0.3],
  outputPeaks: [0.45, 0.4, 0.2, 0.18],
  tracks: [
    TrackLevels(peak: 0.4),
    TrackLevels(peak: 0.55),
    TrackLevels.silent,
    TrackLevels(peak: 0.1),
  ],
);

void main() {
  setUpAll(() async {
    registerFallbackValue(const FxAddress(stage: FxStage.track));
    registerFallbackValue(<FxAddress, List<TrackEffect>>{});
    if (!rendersScreenshots) return;
    await loadFxStompArt();
  });

  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late SettingsRepository settings;

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    settings = SettingsRepository(store: FakeKeyValueStore());
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(() => repository.state).thenReturn(_rig);
    when(() => repository.meters).thenReturn(_meters);
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.mixGeneration).thenReturn(0);
    when(repository.readInterfaceInputs).thenAnswer(
      (_) async => const InterfaceInputs(
        status: InterfaceInputsStatus.controls,
        phantomSwitches: [
          PhantomSwitch(firstInput: 1, lastInput: 1, on: true),
        ],
      ),
    );
    when(() => repository.laneCount(any())).thenAnswer((call) {
      final channel = call.positionalArguments.first as int;
      return _rig.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.lanes
              .length ??
          0;
    });
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.inputSetup).thenReturn(_rig.inputSetup);
    when(() => repository.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorEffects(any())).thenReturn(const []);
    when(() => repository.monitorChainEnabled(any())).thenReturn(true);
    when(() => repository.allMonitors()).thenReturn({
      0: InputMonitor(
        input: 0,
        mode: MonitorMode.on,
        effects: [
          _fx('m1', TrackEffectType.drive, placement: FxPlacement.pre),
          _fx('m2', TrackEffectType.delay),
        ],
      ),
      1: const InputMonitor(input: 1, mode: MonitorMode.auto),
      2: const InputMonitor(input: 2, outputMask: 0xF),
    });
  });

  Future<void> pump(WidgetTester tester, {Locale? locale}) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    when(() => bloc.state).thenReturn(_rig);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: _rig);
    final inputs = InputsCubit(repository: repository, settings: settings);
    final outputs = OutputsCubit(repository: repository, settings: settings);
    final monitors = MonitorCubit(
      fxPersistence: FxChainPersistence(looper: repository),
      repository: repository,
      settings: settings,
      mixSettings: testMixSettings(repository, settings: settings),
    )..projectFromRepository();
    final tracks = TracksCubit(settings: settings);
    for (final cubit in <BlocBase<Object?>>[
      inputs,
      outputs,
      monitors,
      tracks,
    ]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    await inputs.rename(0, 'Guitar');
    await inputs.rename(1, 'Vocal mic');
    await inputs.rename(2, 'Synth');
    await outputs.rename(0, 'Main');
    await outputs.rename(1, 'Monitor');
    await tracks.rename(0, 'GUITAR');
    await tracks.rename(1, 'BOOM');
    await tracks.rename(2, 'RC20');
    await tracks.rename(3, 'VOX');
    final control = _MockControlCubit();
    when(() => control.state).thenReturn(const ControlState());
    final tempo = _MockTempoCubit();
    when(() => tempo.state)
        .thenReturn(const TempoState(bpm: 84, clickOutputMask: 0xC));
    final backing = _MockBackingMixCubit();
    when(() => backing.state)
        .thenReturn(const BackingMixState());

    await tester.pumpWidget(
      MaterialApp(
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
          value: repository,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<LooperBloc>.value(value: bloc),
              BlocProvider.value(value: inputs),
              BlocProvider.value(value: outputs),
              BlocProvider.value(value: monitors),
              BlocProvider.value(value: tracks),
              BlocProvider<ControlCubit>.value(value: control),
              BlocProvider<TempoCubit>.value(value: tempo),
              BlocProvider<BackingMixCubit>.value(value: backing),
            ],
            child: const Scaffold(body: SoundPage()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Sound', (tester) async {
    await pump(tester);
    await expectLater(
      find.byType(SoundPage),
      matchesGoldenFile('goldens/sound.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Sound, in Spanish', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await expectLater(
      find.byType(SoundPage),
      matchesGoldenFile('goldens/sound_es.png'),
    );
  }, skip: !rendersScreenshots);
}
