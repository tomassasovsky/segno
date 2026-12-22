import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

const int _keys = kInstrumentSourceBase;

LooperState _rig(TrackState state) => LooperState(
  tracks: [
    Track(
      state: state,
      lengthFrames: 48000,
      lanes: const [Lane(inputChannel: _keys, lengthFrames: 48000)],
    ),
  ],
  liveSources: const [
    LiveSource.instrument(slot: 0, instrument: 'k', name: 'Keys'),
  ],
  status: const EngineStatus(
    isConnected: true,
    devicePresent: true,
    inputChannels: 2,
  ),
);

void main() {
  test("an instrument's row names its tracks and locks them while it "
      'records, as a jack row does', () {
    final recording = soundTableFacts(_rig(TrackState.recording));
    expect(recording.instruments.single.input, _keys);
    expect(recording.instruments.single.tracks, [0]);
    expect(recording.instruments.single.locked, isTrue);

    final playing = soundTableFacts(_rig(TrackState.playing));
    expect(playing.instruments.single.locked, isFalse);
  });
}
