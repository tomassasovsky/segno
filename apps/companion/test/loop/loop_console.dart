import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';

import '../outputs/routing.dart';
import '../playing/scripted_console.dart';

/// A [ScriptedConsole] with eight tracks and two inputs, in the mode where
/// each track can have a loop length of its own.
class LoopConsole extends ScriptedConsole {
  new() : _inputs = const [0, 1] {
    rig(mode: LooperMode.sync);
    transport(signatureLocked: false);
    recording();
    playback();
    click();
    clickPan();
    route();
    input(0, 'Vocal mic');
    input(1, 'Guitar');
    for (var channel = 0; channel < 8; channel++) {
      track(channel, TrackState.playing);
    }
  }

  /// It has said nothing yet.
  new silent() : _inputs = const [];

  List<int> _inputs;
  final StreamController<List<int>> _ids = StreamController.broadcast();

  @override
  Stream<List<int>> get inputs => Stream.multi((listener) {
    listener
      ..add(_inputs)
      ..onCancel = _ids.stream.listen(listener.add).cancel;
  });

  /// Plugs in exactly the inputs [ids].
  void plugIn(List<int> ids) => _ids.add(_inputs = ids);

  void recording({
    Map<int, RecordTiming> ownTimings = const {},
    int countIn = 0,
    bool onSound = false,
    bool overdubs = false,
    int bars = 0,
    Map<int, int> ownBars = const {},
    FirstLoopEnd end = FirstLoopEnd.byItself,
    int fade = 0,
    Map<int, int> ownFades = const {},
  }) => say(
    StateKeys.recording,
    RecordingInfo(
      ownTimings: ownTimings,
      countIn: countIn,
      onSound: onSound,
      overdubs: overdubs,
      bars: bars,
      ownBars: ownBars,
      end: end,
      fade: fade,
      ownFades: ownFades,
    ),
  );

  void playback({
    TrackStart start = TrackStart.immediate,
    TrackStop stop = TrackStop.now,
    StopInTracks stopInTracks = StopInTracks.mute,
    bool once = false,
    Map<int, bool> ownOnce = const {},
    bool follows = true,
    Map<int, bool> ownFollows = const {},
    PitchMode pitch = PitchMode.unchanged,
    Map<int, PitchMode> ownPitches = const {},
    LoopQuantize quantize = LoopQuantize.off,
    Map<int, LoopQuantize> ownQuantizes = const {},
    MissingBeat? missingBeat,
  }) => say(
    StateKeys.playback,
    PlaybackInfo(
      start: start,
      stop: stop,
      stopInTracks: stopInTracks,
      once: once,
      ownOnce: ownOnce,
      follows: follows,
      ownFollows: ownFollows,
      pitch: pitch,
      ownPitches: ownPitches,
      quantize: quantize,
      ownQuantizes: ownQuantizes,
      missingBeat: missingBeat,
    ),
  );

  void fade() => say(
    StateKeys.fade,
    const FadeInfo(unit: FadeUnit.loops, time: 1, own: {}),
  );

  void directions() => say(
    StateKeys.directions,
    DirectionsInfo([
      for (var channel = 0; channel < 8; channel++)
        const TrackDirection(reversed: false, canTurn: true),
    ]),
  );

  void click({
    ClickMode mode = ClickMode.rec,
    RecordTiming timing = RecordTiming.loopStart,
  }) => say(StateKeys.click, ClickInfo(mode: mode, gain: 1, timing: timing));

  void clickPan([double pan = 0]) =>
      say(StateKeys.clickPan, ClickPanInfo(pan: pan));

  void input(int id, String name) => say(
    StateKeys.input(id),
    InputInfo(
      name: name,
      source: InputSource.mic,
      pair: false,
      gain: 1,
      pan: 0,
      muted: false,
      heard: InputHeard.on,
      looks: const [],
    ),
  );
}
