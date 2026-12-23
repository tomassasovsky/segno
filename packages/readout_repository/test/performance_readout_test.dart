import 'package:readout_repository/readout_repository.dart';
import 'package:test/test.dart';

void main() {
  const readout = PerformanceReadout(
    selected: ReadoutTrack(
      channel: 2,
      name: 'Bass',
      state: 'recording',
      primary: true,
      bars: 4,
    ),
    tsNum: 3,
    mode: 'fx',
    activeBank: 1,
    tracks: [
      ReadoutTrack(channel: 0, name: 'Gtr', state: 'playing', progress: 0.25),
    ],
    beat: 2,
    loopBar: 3,
    loopBars: 4,
    song: true,
    songNow: 0,
    songNext: 1,
    songBarsLeft: 2,
    songBeatsLeft: 6,
    views: ReadoutViews(
      shown: [ReadoutView.selectedTrack, ReadoutView.time],
      startsOn: ReadoutView.time,
    ),
    tuner: ReadoutTuner(note: 'A', octave: 4, cents: -3),
  );

  group('PerformanceReadout wire format', () {
    test('survives a round trip through the channel payload', () {
      // The payload crosses a method channel between two Flutter engines, so
      // the map is the contract — not the Dart type.
      expect(PerformanceReadout.fromMap(readout.toMap()), readout);
    });

    test('a decoded empty payload is the default readout', () {
      expect(PerformanceReadout.fromMap(const {}), const PerformanceReadout());
    });

    test('ignores unknown fields, so a newer sender is readable', () {
      // A newer main window may grow the payload; an older sub-window must
      // read the fields it knows and drop the rest, never throw.
      final map = readout.toMap()..['someFutureFact'] = 42;
      expect(PerformanceReadout.fromMap(map), readout);
    });

    test('defaults every fact on a partial payload', () {
      final decoded = PerformanceReadout.fromMap(const {'mode': 'mute'});
      expect(decoded.selected, isNull);
      expect(decoded.activeBank, 0);
      expect(decoded.goodbye, ReadoutGoodbye.none);
      expect(decoded.tracks, isEmpty);
      expect(decoded.songNow, -1);
      expect(decoded.songNext, -1);
      expect(decoded.views, const ReadoutViews());
      expect(decoded.tuner, isNull);
    });

    test('a garbled selected track decodes to none, never throws', () {
      expect(
        PerformanceReadout.fromMap(const {'selected': 'GUITAR'}).selected,
        isNull,
      );
    });

    test('the selected track defaults its own missing facts', () {
      final track = ReadoutTrack.fromMap(const {'name': 'Keys'});
      expect(track.channel, 0);
      expect(track.state, 'empty');
      expect(track.primary, isFalse);
      expect(track.bars, 0);
      expect(track.defaultName, isFalse);
    });

    test('goodbye tokens decode, unknown ones read as none', () {
      for (final face in ReadoutGoodbye.values) {
        expect(
          PerformanceReadout.fromMap({'goodbye': face.name}).goodbye,
          face,
        );
      }
      expect(
        PerformanceReadout.fromMap(const {'goodbye': 'mark'}).goodbye,
        ReadoutGoodbye.none,
      );
    });

    test('the save step and its progress cross the channel', () {
      const saving = PerformanceReadout(
        goodbye: ReadoutGoodbye.saving,
        savingStep: ReadoutSavingStep.writeSession,
        savingProgress: 0.5,
      );
      final decoded = PerformanceReadout.fromMap(saving.toMap());
      expect(decoded, saving);
      expect(PerformanceReadout.fromMap(const {}).savingStep, isNull);
      expect(PerformanceReadout.fromMap(const {}).savingProgress, 0);
      expect(
        PerformanceReadout.fromMap(const {'savingStep': 'later'}).savingStep,
        isNull,
      );
    });

    test('the Track display dim crosses the channel; a sender without it '
        'means none', () {
      const dimmed = PerformanceReadout(brightness: 0.3);
      expect(PerformanceReadout.fromMap(dimmed.toMap()).brightness, 0.3);
      expect(PerformanceReadout.fromMap(const {}).brightness, 1);
    });

    test("a recording take's count crosses the channel (#1936)", () {
      const readout = PerformanceReadout(
        selected: ReadoutTrack(
          channel: 2,
          name: 'Vox',
          state: 'recording',
          captureBar: 2,
          captureOfBars: 4,
        ),
      );
      expect(PerformanceReadout.fromMap(readout.toMap()), readout);
      expect(
        PerformanceReadout.fromMap(readout.toMap()).selected!.captureCount,
        (bar: 2, ofBars: 4, seconds: 0, approxBars: 0),
      );
    });

    test('High contrast crosses the channel; a sender without it means '
        'standard', () {
      const readout = PerformanceReadout(highContrast: true);
      expect(PerformanceReadout.fromMap(readout.toMap()), readout);
      expect(PerformanceReadout.fromMap(const {}).highContrast, isFalse);
    });

    test('a garbled dim reads as none', () {
      expect(PerformanceReadout.fromMap(const {'dimmed': 1}).dimmed, isFalse);
    });

    test('garbled tracks are left out, never thrown', () {
      final decoded = PerformanceReadout.fromMap(const {
        'tracks': [
          'Gtr',
          {'channel': 1, 'name': 'Bass', 'state': 'playing'},
        ],
      });
      expect(decoded.tracks.map((track) => track.name), ['Bass']);
      expect(PerformanceReadout.fromMap(const {'tracks': 3}).tracks, isEmpty);
    });
  });
}
