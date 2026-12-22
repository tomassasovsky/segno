import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/sound_rig.dart';

import '../../helpers/sound_harness.dart';

void main() {
  test('lists a stereo pair once, the instruments and the outputs', () {
    final rig = SoundRig.of(soundBoardRig(instruments: 2));
    expect(rig.inputs, [
      (input: 0, paired: false),
      (input: 1, paired: false),
      (input: 2, paired: true),
    ]);
    expect(rig.instruments, hasLength(2));
    expect(rig.channels, hasLength(8));
    expect(rig.buses, 2);
  });

  test('has only the tracks with no interface', () {
    final rig = SoundRig.of(const LooperState(tracks: [Track()]));
    expect(rig.inputs, isEmpty);
    expect(rig.buses, 0);
    expect(rig.channels, [0]);
  });

  test("a track's inputs lock only while that track captures", () {
    const state = LooperState(
      tracks: [
        Track(state: TrackState.recording, lanes: [Lane(inputChannel: 0)]),
        Track(channel: 1, lanes: [Lane(inputChannel: 0)]),
      ],
    );
    expect(TrackRoute.of(state, 0).canSwitch(0), isFalse);
    expect(TrackRoute.of(state, 1).canSwitch(0), isTrue);
  });

  test('a full track gives up an input but takes no more', () {
    final state = LooperState(
      tracks: [
        Track(
          lanes: [for (var i = 0; i < kMaxLanes; i++) Lane(inputChannel: i)],
        ),
      ],
    );
    final route = TrackRoute.of(state, 0);
    expect(route.canSwitch(0), isTrue);
    expect(route.canSwitch(kMaxLanes), isFalse);
  });

  test('switching an output sets or clears both its jacks', () {
    expect(toggledBusMask(0x3, 1, channels: 4), 0xF);
    expect(toggledBusMask(0xF, 0, channels: 4), 0xC);
    // A route saved on a wider rig stays listed, so it can go.
    expect(soundBuses(0x30, buses: 2), [0, 1, 2]);
  });
}
