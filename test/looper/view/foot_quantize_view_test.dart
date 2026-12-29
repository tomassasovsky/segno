import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_quantize_view.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_stage.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

Track _track(
  int channel, {
  LoopQuantize? own,
  LoopQuantizeState status = LoopQuantizeState.asPlayed,
  TrackState state = TrackState.playing,
}) => Track(
  channel: channel,
  state: state,
  lengthFrames: 96000,
  loopQuantizeOverride: own,
  loopQuantizeState: status,
);

const _eighths = LoopQuantize(LoopQuantizeNote.eighth, amount: 80);
const _triplets = LoopQuantize(LoopQuantizeNote.eighthTriplet);
const LoopQuantize _off = LoopQuantize.off;
const LoopQuantizeState _corrected = LoopQuantizeState.corrected;
const LoopQuantizeState _preparing = LoopQuantizeState.preparing;

LooperState _state(
  List<Track> tracks, {
  LoopQuantize byDefault = LoopQuantize.off,
  bool asPlayed = false,
  LooperMode mode = LooperMode.multi,
}) => LooperState(
  tracks: tracks,
  defaultLoopQuantize: byDefault,
  loopQuantizeBypass: asPlayed,
  transport: TransportState(looperMode: mode),
);

void main() {
  late FakeAudioEngine engine;
  late LooperRepository repository;
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    engine = FakeAudioEngine();
    repository = LooperRepository(engine: engine, ticker: const Stream.empty());
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  Future<void> pump(
    WidgetTester tester,
    LooperState state, {
    Set<int> selected = const {},
    int bank = 0,
  }) async {
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.quantize,
        activeBank: bank,
        footQuantize: FootQuantizeSelection(channels: selected),
      ),
    );
    whenListen(looper, const Stream<LooperState>.empty(), initialState: state);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: MultiBlocProvider(
          // A second pump is a new screen, not the last one rebuilt.
          key: UniqueKey(),
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const Scaffold(body: FootQuantizeView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  FootColumn column(WidgetTester tester, int channel) => tester
      .widgetList<FootColumn>(find.byType(FootColumn))
      .singleWhere((column) => column.channel == channel);

  FootReading reading(WidgetTester tester, int channel) => tester
      .widgetList<FootReading>(find.byType(FootReading))
      .singleWhere((reading) => reading.channel == channel);

  FootPedal card(WidgetTester tester, PedalButton button) => tester
      .widget<FootPedalTarget>(
        find.ancestor(
          of: pedal(button),
          matching: find.byType(FootPedalTarget),
        ),
      )
      .pedal;

  testWidgets('a column shows its own value or the default, with "triplet" '
      'small, and an empty one shows none', (tester) async {
    await pump(
      tester,
      _state([
        _track(0, own: _triplets, status: _corrected),
        _track(1, status: _corrected),
        _track(2, own: _off),
        const Track(channel: 3),
      ], byDefault: _eighths),
      selected: {0},
    );
    expect(find.byType(FootReading), findsNWidgets(3));
    for (final (channel, value, unit, note, quiet) in [
      (0, '1/8', 'triplet', '100%', false),
      (1, '1/8', null, '80%', false),
      (2, 'Off', null, '', true),
    ]) {
      final shown = reading(tester, channel);
      expect(shown.value, value);
      expect(shown.unit, unit);
      expect(shown.note, note);
      expect(shown.quiet, quiet);
      expect(column(tester, channel).selected, channel == 0);
      expect(column(tester, channel).dimmed, channel != 0);
    }
  });

  testWidgets('the line under the value says when it is heard', (tester) async {
    const taking = TrackState.recording;
    const dubbing = TrackState.overdubbing;
    for (final (track, note, quiet) in [
      (_track(0, own: _eighths, status: _preparing), 'Preparing', true),
      (_track(0, own: _off, status: _corrected), 'Preparing', true),
      (_track(0, own: _eighths, state: taking), '80% after the take', true),
      (_track(0, state: taking), 'Recording', true),
      (
        _track(0, own: _eighths, status: _corrected, state: dubbing),
        '80% · overdubbing',
        false,
      ),
      (
        _track(0, own: _eighths, status: _preparing, state: dubbing),
        '80% after the overdub',
        true,
      ),
      (_track(0, state: dubbing), 'Overdubbing', true),
      (
        _track(0, status: _corrected, state: dubbing),
        'After the overdub',
        true,
      ),
      // A loop with no beat grid.
      (_track(0, own: _eighths), 'As played', true),
      (_track(0), 'Select', true),
    ]) {
      await pump(tester, _state([track]));
      expect(reading(tester, 0).note, note);
      expect(reading(tester, 0).quiet, quiet, reason: note);
    }
  });

  testWidgets('Undo and Clear name the value they lead to', (tester) async {
    Future<(String, String)> presses(
      List<LoopQuantize> settings, {
      Set<int> selected = const {0, 1},
    }) async {
      await pump(
        tester,
        _state([
          for (final (channel, own) in settings.indexed)
            _track(channel, own: own),
        ]),
        selected: selected,
      );
      return (
        card(tester, PedalButton.undo).press,
        card(tester, PedalButton.clear).press,
      );
    }

    expect(await presses([_eighths, _eighths]), ('1/4', '1/8 T'));
    expect(await presses([_eighths, _off]), ('Coarser', 'Finer'));
    expect(await presses([_off, _off]), ('Limit', '1/4'));
    expect(card(tester, PedalButton.undo).hold, 'Off');
    expect(card(tester, PedalButton.undo).pressAvailable, isTrue);
    expect(await presses([_eighths, _off], selected: const {}), (
      'Coarser',
      'Finer',
    ));
    expect(card(tester, PedalButton.undo).pressAvailable, isFalse);
    expect(card(tester, PedalButton.clear).holdAvailable, isFalse);
  });

  testWidgets("Rec/Play's hold plays every loop as played and back, and is "
      'not offered where a take starts or ends', (tester) async {
    await pump(tester, _state([_track(0, own: _eighths, status: _corrected)]));
    expect(card(tester, PedalButton.recPlay).press, 'TRACK 1');
    expect(card(tester, PedalButton.recPlay).hold, 'As played');
    await pump(tester, _state([_track(0, own: _eighths)], asPlayed: true));
    expect(card(tester, PedalButton.recPlay).hold, 'Quantize on');
    expect(reading(tester, 0).note, 'As played');
    expect(reading(tester, 0).quiet, isTrue);
    for (final track in [
      const Track(),
      _track(0, state: TrackState.recording),
      _track(0, state: TrackState.overdubbing),
    ]) {
      await pump(tester, _state([track]));
      expect(card(tester, PedalButton.recPlay).hold, isNull);
    }
  });

  testWidgets('with no beat every track is as played and the pedals that '
      'change Quantize are faint', (tester) async {
    await pump(
      tester,
      _state([_track(0, own: _eighths)], mode: LooperMode.free),
      selected: {0},
    );
    expect(reading(tester, 0).value, '1/8');
    expect(reading(tester, 0).note, 'As played');
    expect(reading(tester, 0).quiet, isTrue);
    for (final button in [PedalButton.undo, PedalButton.clear]) {
      expect(card(tester, button).pressAvailable, isFalse);
      expect(card(tester, button).holdAvailable, isFalse);
    }
    expect(card(tester, PedalButton.recPlay).pressAvailable, isTrue);
    expect(card(tester, PedalButton.recPlay).holdAvailable, isFalse);
  });

  testWidgets('Bank says how many selected tracks are on the other '
      'bank', (tester) async {
    final tracks = [for (var c = 0; c < 8; c++) _track(c)];
    await pump(tester, _state(tracks), selected: {0, 4, 5});
    expect(card(tester, PedalButton.bank).press, 'Bank B · 2 selected');
    await pump(tester, _state(tracks), selected: {0});
    expect(card(tester, PedalButton.bank).press, 'Bank B');
  });
}
