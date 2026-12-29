import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show
        ClickMode,
        EngineReopened,
        EngineStatus,
        FxAddress,
        FxStage,
        InputSetup,
        Lane,
        LiveSource,
        LooperState,
        ReopenOutcome,
        Track,
        TrackState,
        UndoableClear;
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/app/view/standing_notices.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_mix.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/common/top_bar_layout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';
import '../../helpers/text_fit.dart';

class _MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

class _MockInputsCubit extends MockCubit<InputsState> implements InputsCubit;

class _MockMonitorCubit extends MockCubit<MonitorState> implements MonitorCubit;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

/// The names of the routes pushed.
class _Pushed extends NavigatorObserver {
  final names = <String?>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      names.add(route.settings.name);
}

class _MockOutputsCubit extends MockCubit<OutputsState> implements OutputsCubit;

/// The console's standing conditions as must-act messages (#1562): raised
/// while they hold, cleared the moment they are over, on whatever screen is
/// up.
void main() {
  late _MockAudioSetupCubit audio;
  late StreamController<AudioSetupState> audioStates;
  late _MockLooperBloc looper;
  late StreamController<LooperState> looperStates;
  late NoticesCubit notices;
  late StageEditCubit edits;
  late BackingState backing;
  late int backingMask;
  late int clickMask;
  late StreamController<BackingMixState> mixStates;
  late _Pushed pushed;

  const connected = LooperState(status: EngineStatus(isConnected: true));

  setUpAll(() async {
    registerFallbackValue(const LooperFxHoldNoticeDismissed());
    registerFallbackValue(const LooperMissingPortsDismissed());
    // The console's faces, so a message's body is measured as drawn.
    await loadBundledFonts();
  });

  setUp(() {
    audio = _MockAudioSetupCubit();
    audioStates = StreamController<AudioSetupState>();
    looper = _MockLooperBloc();
    looperStates = StreamController<LooperState>();
    notices = NoticesCubit();
    backing = const BackingState();
    backingMask = 0;
    clickMask = 0;
    mixStates = StreamController<BackingMixState>();
    addTearDown(() => unawaited(mixStates.close()));
    pushed = _Pushed();
    addTearDown(resetSegnoNavigatorForTest);
    addTearDown(notices.close);
    edits = StageEditCubit();
    addTearDown(edits.close);
    // Never awaited: a controller nothing listened to never finishes closing.
    addTearDown(() => unawaited(audioStates.close()));
    addTearDown(() => unawaited(looperStates.close()));
  });

  Future<void> pump(
    WidgetTester tester, {
    AudioSetupState audioState = const AudioSetupState(),
    LooperState looperState = connected,
  }) async {
    whenListen(audio, audioStates.stream, initialState: audioState);
    whenListen(looper, looperStates.stream, initialState: looperState);
    final tracks = _MockTracksCubit();
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(
        names: ['', '', 'Vox', '', '', '', '', ''],
      ),
    );
    final inputs = _MockInputsCubit();
    whenListen(
      inputs,
      const Stream<InputsState>.empty(),
      initialState: const InputsState(names: {0: 'Guitar', 6: 'Choir'}),
    );
    final outputs = _MockOutputsCubit();
    whenListen(
      outputs,
      const Stream<OutputsState>.empty(),
      initialState: const OutputsState(),
    );
    final mix = stageBackingMix();
    whenListen(
      mix,
      mixStates.stream,
      initialState: BackingMixState(mix: BackingMix(outputMask: backingMask)),
    );
    final monitors = _MockMonitorCubit();
    whenListen(
      monitors,
      const Stream<MonitorState>.empty(),
      initialState: const MonitorState(),
    );
    final tempo = _MockTempoCubit();
    whenListen(
      tempo,
      const Stream<TempoState>.empty(),
      initialState: TempoState(
        clickMode: ClickMode.playRec,
        clickOutputMask: clickMask,
      ),
    );
    final catalogue = FxCatalogueCubit(
      repository: TestFxCatalogue(),
      log: silentLog,
    );
    addTearDown(catalogue.close);
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider<AudioSetupCubit>.value(value: audio),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<StageEditCubit>.value(value: edits),
          BlocProvider<TracksCubit>.value(value: tracks),
          BlocProvider<InputsCubit>.value(value: inputs),
          BlocProvider<OutputsCubit>.value(value: outputs),
          BlocProvider<BackingCubit>.value(
            value: stageBacking(BackingCubitState(backing: backing)),
          ),
          BlocProvider<BackingMixCubit>.value(value: mix),
          BlocProvider<MonitorCubit>.value(value: monitors),
          BlocProvider<TempoCubit>.value(value: tempo),
          BlocProvider<FxCatalogueCubit>.value(value: catalogue),
        ],
        child: StandingNotices(
          child: Navigator(
            key: segnoNavigatorKey,
            observers: [pushed],
            onGenerateRoute: (settings) => MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => const Scaffold(
                body: Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    height: 96,
                    child: NoticeBar(
                      child: TopBarLayout(
                        leading: SizedBox.shrink(),
                        centre: NoticeBarMessage(),
                        trailing: SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      notices: notices,
    );
    await tester.pump();
  }

  String? bannerId() => notices.state.banner?.notice.id;

  testWidgets('raises nothing while nothing is wrong', (tester) async {
    await pump(tester);
    expect(notices.state.banners, isEmpty);
  });

  group('an interface on the shared USB port (SEG-302)', () {
    const shared = AudioSetupState(sharedPortDevice: 'Scarlett 4i4 USB');

    testWidgets('is a warning with a way to dismiss it and no other button', (
      tester,
    ) async {
      await pump(tester, audioState: shared);
      expect(bannerId(), AppNoticeId.sharedPort);
      expect(notices.state.banner?.notice.tone, NoticeTone.warning);
      expect(notices.state.banner?.notice.action, isNull);
      await tester.tap(find.byKey(const Key('sharedPort_dismiss')));
      verify(() => audio.dismissSharedPort()).called(1);
    });

    testWidgets('stands while a track records', (tester) async {
      await pump(
        tester,
        audioState: shared,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true),
          tracks: [Track(state: TrackState.recording)],
        ),
      );
      expect(bannerId(), AppNoticeId.sharedPort);
      verifyNever(() => looper.add(any()));
    });

    testWidgets('goes when dismissed, and when the interface is moved', (
      tester,
    ) async {
      await pump(tester, audioState: shared);
      for (final gone in [
        shared.copyWith(sharedPortDismissed: true),
        const AudioSetupState(),
      ]) {
        audioStates.add(gone);
        await tester.pump();
        expect(notices.state.banners, isEmpty);
        audioStates.add(shared);
        await tester.pump();
        expect(bannerId(), AppNoticeId.sharedPort);
      }
    });
  });

  group('a lost audio interface', () {
    testWidgets('is critical, names the device and offers Open setup', (
      tester,
    ) async {
      await pump(
        tester,
        audioState: const AudioSetupState(
          deviceConnectivity: DeviceConnectivity.lost,
          connectivityDeviceName: 'Scarlett 2i2',
        ),
        // The engine stops with it; the engine-stopped message never stands
        // beside it.
        looperState: const LooperState(),
      );
      expect(bannerId(), AppNoticeId.deviceLost);
      expect(notices.state.banners, hasLength(1));
      expect(notices.state.banner?.notice.tone, NoticeTone.critical);
      expect(find.text('Scarlett 2i2 unplugged'), findsOneWidget);
      expect(find.byKey(const Key('deviceLost_setup')), findsOneWidget);
    });

    testWidgets('with no name known says the plain line', (tester) async {
      await pump(
        tester,
        audioState: const AudioSetupState(
          deviceConnectivity: DeviceConnectivity.lost,
        ),
      );
      expect(find.text('Audio interface unplugged'), findsOneWidget);
    });

    testWidgets('a boot that waits for it says so, and when it comes back', (
      tester,
    ) async {
      await pump(
        tester,
        audioState: const AudioSetupState(
          deviceConnectivity: DeviceConnectivity.waiting,
        ),
      );
      expect(bannerId(), AppNoticeId.deviceLost);
      expect(find.text('Waiting for the audio interface'), findsOneWidget);
      expect(find.text('Audio starts when it is back'), findsOneWidget);
    });

    testWidgets('a boot that waits for a known one names it', (tester) async {
      await pump(
        tester,
        audioState: const AudioSetupState(
          deviceConnectivity: DeviceConnectivity.waiting,
          connectivityDeviceName: 'Scarlett 4i4 USB',
        ),
      );
      expect(find.text('Waiting for Scarlett 4i4 USB'), findsOneWidget);
    });

    for (final (captureId, line) in [
      (':2,1', 'Waiting for Scarlett 4i4 USB'),
      (':3,0', 'Waiting for the audio interface'),
    ]) {
      testWidgets('with $captureId recording, a boot says "$line"', (
        tester,
      ) async {
        await pump(
          tester,
          audioState: AudioSetupState(
            deviceConnectivity: DeviceConnectivity.waiting,
            connectivityDeviceName: 'Scarlett 4i4 USB',
            playbackDeviceId: ':2,0',
            captureDeviceId: captureId,
          ),
        );
        expect(find.text(line), findsOneWidget);
      });
    }

    testWidgets('clears the moment the device returns', (tester) async {
      await pump(
        tester,
        audioState: const AudioSetupState(
          deviceConnectivity: DeviceConnectivity.lost,
        ),
      );
      expect(bannerId(), AppNoticeId.deviceLost);
      audioStates.add(
        const AudioSetupState(deviceConnectivity: DeviceConnectivity.restored),
      );
      await tester.pump();
      expect(notices.state.banners, isEmpty);
    });
  });

  testWidgets('loops cleared on the way back are critical, with Library', (
    tester,
  ) async {
    await pump(
      tester,
      audioState: const AudioSetupState(
        deviceConnectivity: DeviceConnectivity.restoredCleared,
        engineStatus: EngineStatus(
          reopen: EngineReopened(
            outcome: ReopenOutcome.clearedRate,
            droppedTracks: 0,
            sampleRate: 44100,
            previousSampleRate: 48000,
          ),
        ),
      ),
    );
    expect(bannerId(), AppNoticeId.deviceMaterialCleared);
    expect(find.text('The loops were cleared'), findsOneWidget);
    expect(
      find.byKey(const Key('deviceMaterialCleared_library')),
      findsOneWidget,
    );
  });

  group('the engine', () {
    testWidgets('stopped with a device present is critical, with Open '
        'setup', (tester) async {
      await pump(tester, looperState: const LooperState());
      expect(bannerId(), AppNoticeId.engineStopped);
      expect(find.text('Audio engine stopped'), findsOneWidget);
      looperStates.add(connected);
      await tester.pump();
      expect(notices.state.banners, isEmpty);
    });

    testWidgets('starting is neutral and ends by itself', (tester) async {
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true, warmingUp: true),
        ),
      );
      expect(bannerId(), AppNoticeId.audioStarting);
      expect(notices.state.banner?.notice.tone, NoticeTone.neutral);
      expect(notices.state.banner?.notice.action, isNull);
      looperStates.add(connected);
      await tester.pump();
      expect(notices.state.banners, isEmpty);
    });
  });

  group('inputs and outputs the interface lacks (#1421)', () {
    testWidgets('says how many there are and offers a close cross', (
      tester,
    ) async {
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true, outputChannels: 2),
          missingOutputs: [2, 3],
        ),
      );
      expect(bannerId(), AppNoticeId.missingPorts);
      expect(find.text('2 connections are missing'), findsOneWidget);
      expect(find.text('Dismiss'), findsNothing);
      expect(find.bySemanticsLabel('Dismiss'), findsOneWidget);
      await tester.tap(find.byKey(const Key(AppNoticeId.missingPortsDismiss)));
      verify(() => looper.add(const LooperMissingPortsDismissed())).called(1);
    });

    for (final (inputs, outputs, english, spanish) in [
      (const [4], const <int>[], 'Input 5 is missing', 'Falta la entrada 5'),
      (const [6], const <int>[], 'Choir is missing', 'Falta Choir'),
      (
        const <int>[],
        const [1],
        'Outputs 3–4 are missing',
        'Faltan las salidas 3–4',
      ),
      (
        const [4, 5],
        const [1],
        '3 connections are missing',
        'Faltan 3 conexiones',
      ),
    ]) {
      testWidgets('says "$english" in one line', (tester) async {
        await pump(
          tester,
          looperState: LooperState(
            status: const EngineStatus(isConnected: true),
            missingInputs: inputs,
            missingOutputs: outputs,
          ),
        );
        expect(find.text(english), findsOneWidget);
        final notice = notices.state.banner!.notice;
        expect(
          notice.title(lookupAppLocalizations(const Locale('es'))),
          spanish,
        );
        expect(notice.body, isNull);
      });
    }

    test('the button leads to what uses one: a track, a live input, the '
        'click or the backing', () {
      const looper = LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          inputChannels: 2,
          outputChannels: 2,
        ),
        outputBusCount: 1,
        tracks: [
          Track(lanes: [Lane(inputChannel: 0)]),
          Track(channel: 1, lanes: [Lane(inputChannel: 0, outputMask: 0xF)]),
          Track(channel: 2, lanes: [Lane(inputChannel: 4)]),
        ],
      );
      SoundSpot? at(List<int> inputs, List<int> outputs) => missingPortsSpot(
        looper,
        inputs: inputs,
        outputs: outputs,
        liveMasks: {1: 0x30, 5: 0xC00},
        clickMask: 0xC0,
        backingMask: 0x300,
      );
      expect(at([4], []), const ChainSpot(FxDestination.recordedTrack(2)));
      expect(at([4], [1]), const ChainSpot(FxDestination.recordedTrack(1)));
      expect(at([], [2]), const ChainSpot(FxDestination.liveInput(1)));
      expect(at([], [3]), const PlayerSpot(SoundPlayer.click));
      expect(at([], [4]), const PlayerSpot(SoundPlayer.backing));
      // Only an input the device lacks uses it: no board to show.
      expect(at([], [5]), isNull);
    });

    test('Sound opens on a track with no recording first: its inputs can '
        'change', () {
      const looper = LooperState(
        tracks: [
          Track(
            state: TrackState.playing,
            lengthFrames: 96000,
            lanes: [Lane(inputChannel: 4)],
          ),
          Track(channel: 1, lanes: [Lane(inputChannel: 4)]),
        ],
      );
      expect(
        missingPortsSpot(looper, inputs: [4], outputs: const []),
        const ChainSpot(FxDestination.recordedTrack(1)),
      );
    });

    testWidgets('names an output only the backing file plays through, until '
        'dismissed', (tester) async {
      const item = BackingItem(digest: 'sha256:a', name: 'Song');
      backing = const BackingState(loaded: item);
      backingMask = 0xC;
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true),
          outputBusCount: 1,
        ),
      );
      expect(bannerId(), AppNoticeId.missingPorts);
      expect(find.text('Outputs 3–4 are missing'), findsOneWidget);
      expect(find.text('Open backing'), findsOneWidget);
      await tester.tap(find.byKey(const Key(AppNoticeId.missingPortsDismiss)));
      await tester.pump();
      expect(bannerId(), isNull);
      // Another device that lacks it names it again.
      looperStates.add(
        const LooperState(
          status: EngineStatus(isConnected: true, deviceName: 'Other'),
          outputBusCount: 1,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Outputs 3–4 are missing'), findsOneWidget);
    });

    testWidgets('one of the dismissed outputs switched off names no other', (
      tester,
    ) async {
      backing = const BackingState(
        loaded: BackingItem(digest: 'sha256:a', name: 'Song'),
      );
      backingMask = 0x3C;
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true),
          outputBusCount: 1,
        ),
      );
      await tester.tap(find.byKey(const Key(AppNoticeId.missingPortsDismiss)));
      await tester.pump();
      mixStates.add(const BackingMixState(mix: BackingMix(outputMask: 0xC)));
      await tester.pump();
      await tester.pump();
      expect(bannerId(), isNull);
      mixStates.add(const BackingMixState(mix: BackingMix(outputMask: 0xCC)));
      await tester.pump();
      await tester.pump();
      expect(find.text('Outputs 7–8 are missing'), findsOneWidget);
    });

    testWidgets('a stereo pair of inputs is one', (tester) async {
      await pump(
        tester,
        looperState: LooperState(
          status: const EngineStatus(isConnected: true),
          inputSetup: InputSetup(pairs: const {4: 0}),
          missingInputs: const [4, 5],
        ),
      );
      expect(find.text('Inputs 5–6 are missing'), findsOneWidget);
      expect(
        notices.state.banner!.notice.title(
          lookupAppLocalizations(const Locale('es')),
        ),
        'Faltan las entradas 5–6',
      );
    });

    testWidgets('names the click and the backing on the button when only they '
        'use the output', (tester) async {
      clickMask = 0xC;
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true),
          outputBusCount: 1,
          missingOutputs: [1],
        ),
      );
      expect(find.text('Open click'), findsOneWidget);
    });

    testWidgets('its button follows what still uses the output', (
      tester,
    ) async {
      clickMask = 0xC;
      LooperState playing(int mask) => LooperState(
        status: const EngineStatus(
          isConnected: true,
          devicePresent: true,
          inputChannels: 2,
          outputChannels: 2,
        ),
        outputBusCount: 1,
        missingOutputs: const [1],
        tracks: [
          Track(lanes: [Lane(inputChannel: 0, outputMask: mask)]),
        ],
      );
      await pump(tester, looperState: playing(0xF));
      expect(find.text('Open Sound'), findsOneWidget);
      looperStates.add(playing(0x3));
      await tester.pump();
      await tester.pump();
      expect(find.text('Open click'), findsOneWidget);
    });

    testWidgets('its button opens Sound', (tester) async {
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true),
          missingInputs: [4],
        ),
      );
      await tester.tap(find.byKey(const Key(AppNoticeId.missingPortsOpen)));
      // The route is pushed, not built: the page has its own tests.
      await tester.idle();
      expect(pushed.names.last, segnoSoundRouteName);
    });

    testWidgets('no backing file loaded: its outputs are not in use', (
      tester,
    ) async {
      backingMask = 0xC;
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true),
          outputBusCount: 1,
        ),
      );
      expect(notices.state.banners, isEmpty);
    });

    testWidgets('goes when nothing waits', (tester) async {
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true, outputChannels: 2),
          missingOutputs: [2],
        ),
      );
      expect(bannerId(), AppNoticeId.missingPorts);
      looperStates.add(
        const LooperState(
          status: EngineStatus(isConnected: true, outputChannels: 2),
        ),
      );
      await tester.pump();
      expect(notices.state.banners, isEmpty);
    });
  });

  group('effects held off (#1515)', () {
    final english = lookupAppLocalizations(const Locale('en'));

    LooperState held(List<FxAddress> notice) => LooperState(
      status: const EngineStatus(isConnected: true, outputChannels: 4),
      fxHeld: notice.toSet(),
      fxHoldNotice: notice,
    );

    testWidgets('a warning naming the chains, one name per track', (
      tester,
    ) async {
      await pump(
        tester,
        looperState: held(const [
          FxAddress(stage: FxStage.loop, index: 2, lane: 1),
          FxAddress(stage: FxStage.loop, index: 2),
          FxAddress(stage: FxStage.input),
        ]),
      );
      expect(bannerId(), AppNoticeId.fxHeld);
      expect(notices.state.banner?.notice.tone, NoticeTone.warning);
      expect(find.text('Effects off'), findsOneWidget);
      expect(find.text("Vox and Guitar's input chain"), findsOneWidget);
    });

    LooperState heldTakes(int guitar) => LooperState(
      status: const EngineStatus(isConnected: true, outputChannels: 4),
      tracks: [
        const Track(),
        const Track(channel: 1),
        Track(
          channel: 2,
          lanes: [
            Lane(inputChannel: guitar),
            const Lane(inputChannel: 1),
          ],
        ),
      ],
      fxHeld: {const FxAddress(stage: FxStage.loop, index: 2, lane: 0)},
      fxHoldNotice: const [FxAddress(stage: FxStage.loop, index: 2, lane: 0)],
    );

    testWidgets('a take is named by its track and its input, and follows the '
        'input it records', (tester) async {
      await pump(tester, looperState: heldTakes(0));
      expect(find.text('Vox Guitar'), findsOneWidget);
      looperStates.add(heldTakes(3));
      await tester.pump();
      await tester.pump();
      expect(notices.state.banner!.notice.body!(english), 'Vox Input 4');
    });

    testWidgets('the short words name the track alone', (tester) async {
      await pump(tester, looperState: heldTakes(0));
      expect(notices.state.banner!.notice.shortBody!(english), 'Vox');
    });

    testWidgets('and how many more there are', (tester) async {
      await pump(
        tester,
        looperState: held(const [
          FxAddress(stage: FxStage.track, index: 2),
          FxAddress(stage: FxStage.input),
          FxAddress(stage: FxStage.allTracks),
        ]),
      );
      expect(notices.state.banner!.notice.shortBody!(english), 'Vox +2');
    });

    testWidgets('names first a chain the edit panel is not open on', (
      tester,
    ) async {
      await pump(
        tester,
        looperState: held(const [
          FxAddress(stage: FxStage.track, index: 2),
          FxAddress(stage: FxStage.track, index: 3),
        ]),
      );
      String said() => notices.state.banner!.notice.shortBody!(english);
      expect(said(), 'Vox +1');
      edits.open(const FxDestination.recordedTrack(2));
      await tester.pump();
      expect(said(), isNot(startsWith('Vox')));
      edits.open(const FxDestination.recordedTrack(3));
      await tester.pump();
      expect(said(), 'Vox +1');
    });

    testWidgets("an instrument's live chain is named by the instrument "
        '(#1197)', (tester) async {
      const keys = LiveSource.instrument(
        slot: 0,
        instrument: 'keys',
        name: 'Electric keys',
      );
      await pump(
        tester,
        looperState: LooperState(
          status: const EngineStatus(isConnected: true, outputChannels: 4),
          fxHeld: {FxAddress(stage: FxStage.input, index: keys.source)},
          fxHoldNotice: [FxAddress(stage: FxStage.input, index: keys.source)],
          liveSources: const [keys],
        ),
      );
      expect(bannerId(), AppNoticeId.fxHeld);
      expect(find.text("Electric keys's input chain"), findsOneWidget);
    });

    testWidgets('offers the fix, Open effects, beside a close cross', (
      tester,
    ) async {
      await pump(
        tester,
        looperState: held(const [FxAddress(stage: FxStage.allTracks)]),
      );
      expect(find.byKey(const Key(AppNoticeId.fxHeldOpen)), findsOneWidget);
      expect(find.text('Dismiss'), findsNothing);
      expect(find.bySemanticsLabel('Dismiss'), findsOneWidget);
      await tester.tap(find.byKey(const Key(AppNoticeId.fxHeldDismiss)));
      verify(() => looper.add(const LooperFxHoldNoticeDismissed())).called(1);
    });

    test('Open effects goes to the first chain that is off', () {
      expect(
        fxDestinationOf(const FxAddress(stage: FxStage.input, index: 1)),
        const FxDestination.liveInput(1),
      );
      // A take's own chain, not its whole track's.
      expect(
        fxDestinationOf(
          const FxAddress(stage: FxStage.loop, index: 2, lane: 1),
        ),
        FxDestination.recordedTrack(2, part: FxTrackPart.part(1)),
      );
      expect(
        fxDestinationOf(const FxAddress(stage: FxStage.track, index: 3)),
        const FxDestination.recordedTrack(3),
      );
      expect(
        fxDestinationOf(const FxAddress(stage: FxStage.output, index: 2)),
        const FxDestination.output(2),
      );
    });

    testWidgets('clears when every chain is back on', (tester) async {
      await pump(
        tester,
        looperState: held(const [FxAddress(stage: FxStage.allTracks)]),
      );
      looperStates.add(connected);
      await tester.pump();
      expect(notices.state.banners, isEmpty);
    });
  });

  group('the Clear all message (#1642)', () {
    const undoable = LooperState(
      status: EngineStatus(isConnected: true),
      undoableClear: UndoableClear.all,
    );

    // As the stage raises it after a Clear all.
    void showClearAll() => notices.show(
      Notice(
        id: AppNoticeId.undoClearAll,
        title: (l10n) => l10n.undoClearAllToast,
      ),
    );

    String? messageId() => notices.state.message?.notice.id;

    testWidgets('ends when an Undo from any surface brings the rig back, '
        'with no stage on screen', (tester) async {
      await pump(tester, looperState: undoable);
      showClearAll();
      expect(messageId(), AppNoticeId.undoClearAll);

      // The Undo pedal, the keyboard or a binding: the repository settles
      // the group and the clear is no longer undoable.
      looperStates.add(
        const LooperState(
          status: EngineStatus(isConnected: true),
          tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        ),
      );
      await tester.pump();
      expect(notices.state.message, isNull);
    });

    testWidgets('ends when a new take retires the restore', (tester) async {
      await pump(tester, looperState: undoable);
      showClearAll();

      looperStates.add(
        const LooperState(
          status: EngineStatus(isConnected: true),
          tracks: [Track(state: TrackState.recording)],
        ),
      );
      await tester.pump();
      expect(notices.state.message, isNull);
    });

    testWidgets('stays while the clear can still be undone', (tester) async {
      await pump(tester, looperState: undoable);
      showClearAll();

      looperStates.add(
        const LooperState(
          status: EngineStatus(isConnected: true),
          undoableClear: UndoableClear.all,
          tracks: [Track(clearRestore: true)],
        ),
      );
      await tester.pump();
      expect(messageId(), AppNoticeId.undoClearAll);
      notices.clear(AppNoticeId.undoClearAll);
    });

    testWidgets('leaves another message alone', (tester) async {
      await pump(tester, looperState: undoable);
      notices.show(
        Notice(
          id: AppNoticeId.recordRefused,
          tone: NoticeTone.warning,
          title: (l10n) => l10n.undoClearAllToast,
        ),
      );

      looperStates.add(connected);
      await tester.pump();
      expect(messageId(), AppNoticeId.recordRefused);
      notices.clear(AppNoticeId.recordRefused);
    });
  });
}
