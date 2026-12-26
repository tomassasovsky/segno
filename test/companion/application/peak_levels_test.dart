import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/companion/application/peak_levels.dart';
import 'package:segno/looper/model/sound_rig.dart';

MeterLevels _levels({double track = 0, List<double> inputs = const [0, 0]}) =>
    MeterLevels(
      inputPeaks: inputs,
      tracks: [TrackLevels(peak: track)],
    );

void main() {
  group(PeakLevels, () {
    late PeakLevels peaks;

    setUp(() => peaks = PeakLevels());

    SoundRig rig({Map<int, double> pairs = const {}}) => SoundRig.of(
      LooperState(
        status: const EngineStatus(
          sampleRate: 48000,
          isConnected: true,
          devicePresent: true,
          inputChannels: 2,
        ),
        tracks: const [Track()],
        inputSetup: InputSetup(pairs: pairs),
        liveSources: const [
          LiveSource.instrument(slot: 1, instrument: 'kit', name: 'Kit'),
        ],
      ),
    );

    test('keeps a hit between two reads, once', () {
      peaks
        ..hear(_levels(track: 1))
        ..hear(_levels(track: .2));
      expect(peaks.take(rig()).tracks, [255]);
      // A level that stays is not heard again, and still shows.
      expect(peaks.take(rig()).tracks, [51]);
    });

    test('shows the louder side of a pair, and an instrument by its id', () {
      peaks
        ..hear(_levels(inputs: [.2, .4]))
        ..hearInstruments([0, 2]);
      expect(peaks.take(rig(pairs: {0: 0})).inputs, {
        0: 102,
        kInstrumentSourceBase + 1: 255,
      });
      expect(peaks.take(rig()).inputs, {
        0: 51,
        1: 102,
        kInstrumentSourceBase + 1: 255,
      });
    });

    test('shows silence before it has heard anything', () {
      expect(peaks.take(rig()).tracks, [0]);
    });
  });
}
