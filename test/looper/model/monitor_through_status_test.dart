import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/monitor_through_status.dart';

import '../../helpers/sound_harness.dart';

void main() {
  MonitorThroughStatus of(
    LooperState rig, {
    int channel = 0,
    Map<int, InputMonitor> monitors = const {},
  }) => MonitorThroughStatus.of(
    rig,
    channel,
    monitorOf: (input) =>
        monitors[input] ?? InputMonitor(input: input, mode: MonitorMode.on),
  );

  /// Track 1 selected at Armed, with [change] made to it.
  MonitorThroughState changed(Track Function(Track track) change) =>
      of(soundThroughRig(armedTrack: 0, change: change)).state;

  test('is off on a track that is Off or is not there', () {
    expect(of(soundPedalRig()).state, MonitorThroughState.off);
    expect(of(soundPedalRig(), channel: 40).state, MonitorThroughState.off);
  });

  test('is active on the track that is selected or records', () {
    final armed = of(soundThroughRig(armedTrack: 0));
    expect(armed.state, MonitorThroughState.activeArmed);
    expect(armed.isActive, isTrue);
    expect(of(soundThroughRig()).state, MonitorThroughState.untilSelected);
    for (final mode in [MonitorThrough.armed, MonitorThrough.recording]) {
      expect(
        of(
          soundThroughRig(
            mode: mode,
            change: (track) =>
                soundTrackWith(track, state: TrackState.recording),
          ),
        ).state,
        MonitorThroughState.active,
        reason: mode.name,
      );
    }
    expect(
      of(soundThroughRig(mode: MonitorThrough.recording, armedTrack: 0)).state,
      MonitorThroughState.untilRecording,
    );
  });

  test('an armed track that records or waits to says so, not that it is off '
      'in Mute mode', () {
    for (final (name, change) in <(String, Track Function(Track))>[
      (
        'recording',
        (track) => soundTrackWith(track, state: TrackState.recording),
      ),
      (
        'overdubbing',
        (track) => soundTrackWith(track, state: TrackState.overdubbing),
      ),
      ('pending', (track) => soundTrackWith(track, pending: true)),
      (
        'record counted in',
        (track) =>
            soundTrackWith(track, pendingLaunch: PendingLaunchAction.record),
      ),
      (
        'overdub counted in',
        (track) =>
            soundTrackWith(track, pendingLaunch: PendingLaunchAction.overdub),
      ),
    ]) {
      expect(changed(change), MonitorThroughState.active, reason: name);
    }
    expect(
      changed(
        (track) =>
            soundTrackWith(track, pendingLaunch: PendingLaunchAction.play),
      ),
      MonitorThroughState.activeArmed,
    );
  });

  test('is active on a track that waits to record', () {
    final waiting = soundThroughRig(
      change: (track) => soundTrackWith(track, pending: true),
    );
    expect(of(waiting).state, MonitorThroughState.active);
  });

  test('names the track that takes the live input instead', () {
    final other = of(soundThroughRig(armedTrack: 1, also: 1));
    expect(other.state, MonitorThroughState.otherTrack);
    expect(other.track, 1);
    final records = of(
      soundThroughRig(
        armedTrack: 0,
        other: (track) => soundTrackWith(track, state: TrackState.recording),
      ),
    );
    expect(records.state, MonitorThroughState.otherRecords);
    expect(records.track, 1);
  });

  test('does nothing when something keeps the track from it, not while it '
      'is Off, heard or waits its turn', () {
    for (final rig in [
      soundPedalRig(),
      soundThroughRig(armedTrack: 0),
      soundThroughRig(),
      soundThroughRig(mode: MonitorThrough.recording),
      soundThroughRig(armedTrack: 1, also: 1),
    ]) {
      expect(of(rig).doesNothing, isFalse);
    }
    final needsAlways = of(
      soundThroughRig(armedTrack: 0),
      monitors: const {0: InputMonitor(input: 0, mode: MonitorMode.auto)},
    );
    expect(needsAlways.state, MonitorThroughState.needsAlways);
    expect(needsAlways.doesNothing, isFalse);
    expect(of(soundThroughRig(armedTrack: 0, held: true)).doesNothing, isTrue);
    expect(
      of(
        soundThroughRig(armedTrack: 0),
        monitors: const {0: InputMonitor(input: 0)},
      ).doesNothing,
      isTrue,
    );
  });

  test('says what keeps the track from it', () {
    expect(
      of(soundThroughRig(armedTrack: 0, held: true)).state,
      MonitorThroughState.noRoom,
    );
    for (final (change, state)
        in <(Track Function(Track), MonitorThroughState)>[
          (
            (track) => soundTrackWith(track, effects: const []),
            MonitorThroughState.noEffects,
          ),
          (
            (track) => soundTrackWith(track, chainOn: false),
            MonitorThroughState.effectsOff,
          ),
          (
            (track) => soundTrackWith(track, inputs: const []),
            MonitorThroughState.noInput,
          ),
          (
            (track) => soundTrackWith(track, inputs: const [30]),
            MonitorThroughState.noInput,
          ),
          (
            (track) => soundTrackWith(track, muted: true),
            MonitorThroughState.muted,
          ),
          (
            (track) => soundTrackWith(track, muted: true, byStop: true),
            MonitorThroughState.activeStopped,
          ),
          (
            (track) => soundTrackWith(
              track,
              fade: const FadeImage(amount: 0, target: 0),
            ),
            MonitorThroughState.fadedOut,
          ),
          (
            (track) => soundTrackWith(track, outputMask: 0),
            MonitorThroughState.noOutput,
          ),
        ]) {
      expect(changed(change), state, reason: state.name);
    }
    Track soloed(Track track) => soundTrackWith(track, solo: true);
    expect(
      of(soundThroughRig(armedTrack: 0, other: soloed)).state,
      MonitorThroughState.soloedAway,
    );
    expect(changed(soloed), MonitorThroughState.activeArmed);
  });

  test('says what keeps the live input from being heard', () {
    final armed = soundThroughRig(armedTrack: 0);
    MonitorThroughStatus heard(InputMonitor monitor) =>
        of(armed, monitors: {0: monitor});
    final never = heard(const InputMonitor(input: 0));
    expect(never.state, MonitorThroughState.neverHeard);
    expect(never.inputs, [0]);
    final muted = heard(
      const InputMonitor(input: 0, mode: MonitorMode.on, muted: true),
    );
    expect(muted.state, MonitorThroughState.inputMuted);
    expect(muted.inputs, [0]);
    expect(
      heard(const InputMonitor(input: 0, mode: MonitorMode.auto)).state,
      MonitorThroughState.needsAlways,
    );
  });

  test('says before the track is selected that selecting it is not enough', () {
    const auto = {0: InputMonitor(input: 0, mode: MonitorMode.auto)};
    expect(
      of(soundThroughRig(), monitors: auto).state,
      MonitorThroughState.needsAlways,
    );
    expect(
      of(soundThroughRig(mode: MonitorThrough.recording), monitors: auto).state,
      MonitorThroughState.untilRecording,
    );
  });

  test('needs one lane that is both heard and fed by an open input', () {
    const never = {1: InputMonitor(input: 1)};
    LooperState rig(Lane first) => soundThroughRig(
      armedTrack: 0,
      change: (track) =>
          soundTrackWith(track, lanes: [first, const Lane(inputChannel: 1)]),
    );
    for (final (lane, state) in const [
      (Lane(inputChannel: 0), MonitorThroughState.activeArmed),
      (Lane(inputChannel: 0, muted: true), MonitorThroughState.neverHeard),
      (Lane(inputChannel: 0, outputMask: 0), MonitorThroughState.neverHeard),
    ]) {
      final status = of(rig(lane), monitors: never);
      expect(status.state, state);
    }
  });

  test('names the inputs left out of a track that is heard, and the delay', () {
    final status = of(
      soundThroughRig(
        armedTrack: 0,
        delayFrames: 1216,
        change: (track) => soundTrackWith(track, inputs: const [0, 1]),
      ),
      monitors: const {1: InputMonitor(input: 1)},
    );
    expect(status.state, MonitorThroughState.activeArmed);
    expect(status.never, [1]);
    expect(status.delayMs, 25);
  });

  test('a stereo pair follows the one choice its card shows', () {
    MonitorThroughStatus pair(InputMonitor left) => of(
      soundThroughRig(
        armedTrack: 0,
        inputSetup: InputSetup(pairs: const {0: 0}),
        change: (track) => soundTrackWith(track, inputs: const [0, 1]),
      ),
      monitors: {0: left, 1: const InputMonitor(input: 1)},
    );
    final heard = pair(const InputMonitor(input: 0, mode: MonitorMode.on));
    expect(heard.state, MonitorThroughState.activeArmed);
    expect(heard.never, isEmpty);
    expect(
      pair(const InputMonitor(input: 0)).state,
      MonitorThroughState.neverHeard,
    );
  });
}
