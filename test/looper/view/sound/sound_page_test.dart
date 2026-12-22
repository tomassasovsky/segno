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

import '../../../helpers/helpers.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

class _MockBackingMixCubit extends MockCubit<BackingMixState>
    implements BackingMixCubit;

final _rig = LooperState(
  tracks: const [
    Track(
      state: TrackState.playing,
      lengthFrames: 48000,
      lanes: [Lane(inputChannel: 0, lengthFrames: 48000)],
    ),
    Track(channel: 1, lanes: [Lane(inputChannel: 0)]),
  ],
  allTracksChain: FxChainEnvelope(
    entries: [BuiltInEffect(type: TrackEffectType.reverb, slotId: 'a1')],
  ),
  status: const EngineStatus(
    isConnected: true,
    devicePresent: true,
    // No input rows: the test font is too wide for their Hear live
    // switch, which this test does not look at.
    outputChannels: 2,
  ),
  outputBusCount: 1,
);

void main() {
  setUpAll(() {
    registerFallbackValue(const FxAddress(stage: FxStage.track));
    registerFallbackValue(<FxAddress, List<TrackEffect>>{});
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
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.sessionRevision).thenReturn(0);
    when(repository.readInterfaceInputs)
        .thenAnswer((_) async => InterfaceInputs.none);
    when(() => repository.laneCount(any())).thenReturn(1);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorEffects(any())).thenReturn(const []);
    when(() => repository.monitorChainEnabled(any())).thenReturn(true);
    when(() => repository.allMonitors()).thenReturn(const {});
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    when(() => bloc.state).thenReturn(_rig);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: _rig);
    final control = _MockControlCubit();
    when(() => control.state).thenReturn(const ControlState());
    final tempo = _MockTempoCubit();
    when(() => tempo.state).thenReturn(const TempoState(bpm: 84));
    final backing = _MockBackingMixCubit();
    when(() => backing.state).thenReturn(const BackingMixState());
    // The console's theme and font, as the Sound board is drawn in.
    await tester.pumpWidget(
      MaterialApp(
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
              BlocProvider(
                create: (_) =>
                    InputsCubit(repository: repository, settings: settings),
              ),
              BlocProvider(
                create: (_) =>
                    OutputsCubit(repository: repository, settings: settings),
              ),
              BlocProvider(
                create: (_) => MonitorCubit(
                  fxPersistence: FxChainPersistence(looper: repository),
                  repository: repository,
                  settings: settings,
                  mixSettings: testMixSettings(repository, settings: settings),
                ),
              ),
              BlocProvider(create: (_) => TracksCubit(settings: settings)),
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

  testWidgets('All tracks is the last row in Tracks, with its effects and no '
      'outputs (FxAllTracks)', (tester) async {
    await pump(tester);
    final row = find.byKey(const Key('sound_all_tracks'));
    expect(row, findsOneWidget);
    double top(Finder finder) => tester.getTopLeft(finder).dy;
    expect(top(row), greaterThan(top(find.byKey(const Key('sound_track_1')))));
    expect(top(row), lessThan(top(find.byKey(const Key('sound_backing')))));
    Finder inRow(Finder finder) => find.descendant(of: row, matching: finder);
    expect(inRow(find.text('All tracks')), findsOneWidget);
    expect(inRow(find.text('Reverb')), findsOneWidget);
    expect(inRow(find.bySemanticsLabel('Add effects')), findsOneWidget);
    expect(
      inRow(find.byWidgetPredicate((w) => '${w.key}'.contains('sound_send_'))),
      findsNothing,
    );
    // The track rows have their outputs.
    expect(
      find.descendant(
        of: find.byKey(const Key('sound_track_0')),
        matching: find.byWidgetPredicate(
          (w) => '${w.key}'.contains('sound_send_'),
        ),
      ),
      findsWidgets,
    );
  });
}
