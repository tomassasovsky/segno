import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show
        EngineReopened,
        EngineStatus,
        FxAddress,
        FxStage,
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
import 'package:segno/app/view/standing_notices.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/common/top_bar_layout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';

class _MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

class _MockInputsCubit extends MockCubit<InputsState> implements InputsCubit;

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

  const connected = LooperState(status: EngineStatus(isConnected: true));

  setUpAll(() async {
    registerFallbackValue(const LooperFxHoldNoticeDismissed());
    registerFallbackValue(const LooperOutputFxWaitingDismissed());
    // The console's faces, so a message's body is measured as drawn.
    await loadBundledFonts();
  });

  setUp(() {
    audio = _MockAudioSetupCubit();
    audioStates = StreamController<AudioSetupState>();
    looper = _MockLooperBloc();
    looperStates = StreamController<LooperState>();
    notices = NoticesCubit();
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
      initialState: const InputsState(names: {0: 'Guitar'}),
    );
    final outputs = _MockOutputsCubit();
    whenListen(
      outputs,
      const Stream<OutputsState>.empty(),
      initialState: const OutputsState(),
    );
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider<AudioSetupCubit>.value(value: audio),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<TracksCubit>.value(value: tracks),
          BlocProvider<InputsCubit>.value(value: inputs),
          BlocProvider<OutputsCubit>.value(value: outputs),
          BlocProvider<StageEditCubit>.value(value: edits),
        ],
        child: const StandingNotices(
          child: Scaffold(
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
      notices: notices,
    );
    await tester.pump();
  }

  String? bannerId() => notices.state.banner?.notice.id;

  testWidgets('raises nothing while nothing is wrong', (tester) async {
    await pump(tester);
    expect(notices.state.banners, isEmpty);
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

  group('effects kept for a missing output (#1421)', () {
    testWidgets('names the outputs and offers Dismiss', (tester) async {
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true, outputChannels: 2),
          outputFxWaiting: [2, 3],
        ),
      );
      expect(bannerId(), AppNoticeId.outputFxWaiting);
      expect(find.text('Effects kept for a missing output'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key(AppNoticeId.outputFxWaitingDismiss)),
      );
      verify(() => looper.add(const LooperOutputFxWaitingDismissed()))
          .called(1);
    });

    testWidgets('goes when nothing waits', (tester) async {
      await pump(
        tester,
        looperState: const LooperState(
          status: EngineStatus(isConnected: true, outputChannels: 2),
          outputFxWaiting: [2],
        ),
      );
      expect(bannerId(), AppNoticeId.outputFxWaiting);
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

    testWidgets('nothing is said while the edit panel is open on one, which '
        'says it itself', (tester) async {
      const address = FxAddress(stage: FxStage.track, index: 2);
      await pump(tester, looperState: held(const [address]));
      expect(bannerId(), AppNoticeId.fxHeld);
      edits.open(const FxDestination.recordedTrack(1));
      await tester.pump();
      expect(bannerId(), AppNoticeId.fxHeld);
      edits.open(const FxDestination.recordedTrack(2));
      await tester.pump();
      expect(bannerId(), isNull);
      edits.showTab(StageEditTab.mix);
      await tester.pump();
      expect(bannerId(), AppNoticeId.fxHeld);
      edits.showTab(StageEditTab.effects);
      await tester.pump();
      expect(bannerId(), isNull);
      edits.dismiss();
      await tester.pump();
      expect(bannerId(), AppNoticeId.fxHeld);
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
