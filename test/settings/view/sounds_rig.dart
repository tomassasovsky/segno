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
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

/// An effect as it sits on a chain.
BuiltInEffect soundsFx(String slot, TrackEffectType type) =>
    BuiltInEffect(type: type, slotId: slot);

const FxAddress _guitar = FxAddress(stage: FxStage.input);

/// My sounds over the boards' rig: three inputs, eight tracks and two
/// outputs, whose chains take what the page puts on them.
class SoundsRig {
  /// Creates the rig with the boards' chains.
  new() {
    registerFallbackValue(<FxAddress, List<TrackEffect>>{});
    registerFallbackValue(<TrackEffect>[]);
    final repository = this.repository;
    when(() => repository.looperState).thenAnswer((_) => _states.stream);
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.fxReplayConfirmed)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.state).thenAnswer((_) => state);
    when(() => repository.mixGeneration).thenReturn(1);
    when(() => repository.laneCount(any())).thenReturn(1);
    when(() => repository.sessionRevision).thenReturn(1);
    when(() => repository.bounceRevision).thenReturn(0);
    when(() => repository.inputSetup).thenReturn(InputSetup());
    when(() => repository.fxRoomNs).thenReturn(1000);
    when(() => repository.fxGrowthNs(any())).thenAnswer(
      (call) =>
          (call.positionalArguments.first as Map<FxAddress, Object>).keys.any(
            tooHeavy.contains,
          )
          ? 2000
          : 0,
    );
    when(() => repository.fxRecipesSettled).thenReturn(true);
    when(
      () => repository.settleFxRecipes(
        waitForCallback: true,
        cancelled: any(named: 'cancelled'),
      ),
    ).thenAnswer((_) async => EngineResult.ok);
    when(() => repository.monitorChanges).thenAnswer((_) => _monitors.stream);
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorMode(any())).thenReturn(MonitorMode.auto);
    when(() => repository.monitorOutput(any())).thenReturn(1);
    when(() => repository.monitorVolume(any())).thenReturn(1);
    when(() => repository.monitorMuted(any())).thenReturn(false);
    when(() => repository.monitorChainEnabled(any())).thenReturn(true);
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
    when(() => repository.outputChainEnabled(any())).thenReturn(true);
    when(() => repository.monitorEffects(any())).thenAnswer(
      (call) => at(
        FxAddress(
          stage: FxStage.input,
          index: call.positionalArguments.first as int,
        ),
      ),
    );
    when(() => repository.trackEffects(any())).thenAnswer(
      (call) => at(
        FxAddress(
          stage: FxStage.track,
          index: call.positionalArguments.first as int,
        ),
      ),
    );
    when(() => repository.outputEffects(any())).thenAnswer(
      (call) => at(
        FxAddress(
          stage: FxStage.output,
          index: call.positionalArguments.first as int,
        ),
      ),
    );
    when(repository.allMonitors).thenAnswer(
      (_) => {
        for (var input = 0; input < 3; input++)
          input: InputMonitor(
            input: input,
            effects: at(FxAddress(stage: FxStage.input, index: input)),
          ),
      },
    );
    when(
      () => repository.setMonitorEffects(
        input: any(named: 'input'),
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) => _set(FxStage.input, #input, call));
    when(
      () => repository.setTrackEffects(
        channel: any(named: 'channel'),
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) => _set(FxStage.track, #channel, call));
    when(
      () => repository.setOutputEffects(
        bus: any(named: 'bus'),
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) => _set(FxStage.output, #bus, call));
  }

  final LooperRepository repository = _MockLooperRepository();
  final SettingsRepository settings = SettingsRepository(
    store: FakeKeyValueStore(),
  );
  final NoticesCubit notices = NoticesCubit();
  late final FxPresetsCubit presets = FxPresetsCubit(settings: settings);
  final _states = StreamController<LooperState>.broadcast();
  final _monitors = StreamController<int>.broadcast();

  /// Places that have no processing left for a sound.
  final Set<FxAddress> tooHeavy = {};

  /// Every chain that has effects.
  final Map<FxAddress, List<TrackEffect>> chains = {
    _guitar: [soundsFx('g1', TrackEffectType.drive)],
    const FxAddress(stage: FxStage.track): [
      soundsFx('a1', TrackEffectType.drive),
      soundsFx('a2', TrackEffectType.delay),
    ],
    const FxAddress(stage: FxStage.track, index: 1): [
      soundsFx('b1', TrackEffectType.delay),
      soundsFx('b2', TrackEffectType.reverb),
      soundsFx('b3', TrackEffectType.filter),
      soundsFx('b4', TrackEffectType.drive),
    ],
    const FxAddress(stage: FxStage.track, index: 3): [
      soundsFx('d1', TrackEffectType.echo),
      soundsFx('d2', TrackEffectType.reverb),
    ],
    const FxAddress(stage: FxStage.track, index: 4): [
      soundsFx('e1', TrackEffectType.tremolo),
    ],
  };

  List<TrackEffect> at(FxAddress address) => chains[address] ?? const [];

  /// Track [channel]'s slots.
  List<String?> track(int channel) => [
    for (final fx in at(FxAddress(stage: FxStage.track, index: channel)))
      fx.slotId,
  ];

  EngineResult _set(FxStage stage, Symbol index, Invocation call) {
    final address = FxAddress(
      stage: stage,
      index: call.namedArguments[index]! as int,
    );
    chains[address] = call.namedArguments[#effects]! as List<TrackEffect>;
    if (stage == FxStage.input) {
      _monitors.add(address.index);
    } else {
      _states.add(state);
    }
    return EngineResult.ok;
  }

  /// The rig now: tracks 1 to 6 recorded, 7 and 8 empty.
  LooperState get state => LooperState(
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        Track(
          channel: channel,
          state: channel < 6 ? TrackState.playing : TrackState.empty,
          lengthFrames: channel < 6 ? 48000 : 0,
          lanes: [Lane(inputChannel: 0, lengthFrames: channel < 6 ? 48000 : 0)],
          effects: at(FxAddress(stage: FxStage.track, index: channel)),
        ),
    ],
    status: const EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Scarlett 18i20',
      inputChannels: 3,
      outputChannels: 4,
    ),
    outputBusCount: 2,
  );

  /// Saves [sounds] and shows the page over them.
  Future<void> pump(
    WidgetTester tester, {
    required List<(String, List<TrackEffectType>)> sounds,
    Locale? locale,
    bool largeText = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await settings.saveFxUserPresets(
      FxUserPreset.encodeAll([
        for (final (i, (name, types)) in sounds.indexed)
          FxUserPreset(
            id: 'p$i',
            name: name,
            entries: [for (final type in types) BuiltInEffect(type: type)],
            isRack: types.length > 1,
          ),
      ]),
    );
    final bloc = _MockLooperBloc();
    whenListen(bloc, _states.stream, initialState: state);
    final persistence = FxChainPersistence(looper: repository);
    final inputs = InputsCubit(repository: repository, settings: settings);
    final outputs = OutputsCubit(repository: repository, settings: settings);
    final tracks = TracksCubit(settings: settings);
    final edits = StageEditCubit();
    final monitors = MonitorCubit(
      fxPersistence: persistence,
      repository: repository,
      settings: settings,
      mixSettings: testMixSettings(repository, settings: settings),
    )..projectFromRepository();
    final control = _MockControlCubit();
    when(() => control.state).thenReturn(const ControlState());
    for (final cubit in <BlocBase<Object?>>[
      inputs,
      outputs,
      tracks,
      edits,
      monitors,
      presets,
      notices,
    ]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    for (final (i, name) in ['Guitar', 'Vocal mic', 'Synth'].indexed) {
      await inputs.rename(i, name);
    }
    await outputs.rename(0, 'Main');
    await outputs.rename(1, 'Monitor');
    for (final (i, name) in [
      'GUITAR',
      'BOOM',
      'RC20',
      'VOX',
      'KEYS',
      'SHAKER',
    ].indexed) {
      await tracks.rename(i, name);
    }
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<LooperRepository>.value(value: repository),
          RepositoryProvider.value(value: settings),
          RepositoryProvider.value(value: persistence),
          RepositoryProvider(
            create: (_) => FxEdits(
              looper: repository,
              settings: settings,
              persistence: persistence,
            ),
          ),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider.value(value: inputs),
            BlocProvider.value(value: outputs),
            BlocProvider.value(value: tracks),
            BlocProvider.value(value: edits),
            BlocProvider.value(value: monitors),
            BlocProvider.value(value: presets),
            BlocProvider.value(value: notices),
            BlocProvider<ControlCubit>.value(value: control),
          ],
          child: textSized(
            large: largeText,
            MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              theme: AppTheme.neon,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const SetupSoundsPage(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

/// The boards' twelve sounds.
const List<(String, List<TrackEffectType>)> boardSounds = [
  (
    'Night drive',
    [TrackEffectType.drive, TrackEffectType.delay, TrackEffectType.reverb],
  ),
  ('Clean shimmer', [TrackEffectType.tremolo, TrackEffectType.reverb]),
  ('Dub echo', [TrackEffectType.echo, TrackEffectType.filter]),
  ('Room vox', [TrackEffectType.reverb]),
  ('Fuzz octave', [TrackEffectType.drive, TrackEffectType.octaver]),
  ('Slapback', [TrackEffectType.echo]),
  (
    'Wide pad',
    [TrackEffectType.tremolo, TrackEffectType.delay, TrackEffectType.reverb],
  ),
  ('Octave bass', [TrackEffectType.octaver, TrackEffectType.filter]),
  ('Lo-fi tape', [TrackEffectType.filter, TrackEffectType.tremolo]),
  ('Big hall', [TrackEffectType.reverb]),
  ('Swell', [TrackEffectType.tremolo, TrackEffectType.reverb]),
  ('Dry bite', [TrackEffectType.drive]),
];
