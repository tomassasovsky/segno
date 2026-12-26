import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/companion/application/playhead_anchors.dart';

const _rate = 48000;
const _second = 1000000;

LooperState _loop({
  TrackState track = TrackState.playing,
  int frames = _rate,
  double headRate = 1,
  bool reversed = false,
}) => LooperState(
  status: const EngineStatus(sampleRate: _rate, isConnected: true),
  transport: const TransportState(masterLengthFrames: _rate),
  tracks: [
    Track(
      state: track,
      lengthFrames: frames,
      headRate: headRate,
      reversed: reversed,
    ),
    const Track(channel: 1),
  ],
);

void main() {
  group(PlayheadAnchors, () {
    late PlayheadAnchors anchors;

    setUp(() => anchors = PlayheadAnchors());

    void at(int micros, double position, {LooperState? state}) =>
        anchors.follow(
          state ?? _loop(),
          Playhead(loop: position, tracks: [position, 0]),
          at: micros,
        );

    test('says nothing while the loop goes on as it was said', () {
      at(0, .5);
      expect(anchors.next(session: 1)!.tracks.keys, [0]);
      // 20 ms late is no reason.
      at(_second, .48);
      expect(anchors.next(session: 1), isNull);
      // The seam between the last and the first sample is none either.
      at(_second + 495000, .005);
      expect(anchors.next(session: 1), isNull);
    });

    test('says it again when it is over 30 ms off, or after 2 s', () {
      at(0, 0);
      anchors.next(session: 1);
      at(_second, .04);
      expect(anchors.next(session: 1)!.loop!.position, .04);
      at(3 * _second, .04);
      expect(anchors.next(session: 1), isNotNull);
    });

    test('says a stop, and then nothing more', () {
      at(0, .5);
      anchors.next(session: 1);
      final stopped = _loop(track: TrackState.stopped);
      at(1000, .5, state: stopped);
      final said = anchors.next(session: 1)!;
      expect(said.tracks[0]!.running, isFalse);
      expect(said.loop!.running, isFalse);
      at(60 * _second, .5, state: stopped);
      expect(anchors.next(session: 1), isNull);
    });

    test('says a new length, rate or direction', () {
      at(0, 0);
      expect(anchors.next(session: 1)!.tracks[0]!.lapMicros, _second);
      at(0, 0, state: _loop(headRate: .5));
      expect(anchors.next(session: 1)!.tracks[0]!.lapMicros, 2 * _second);
      at(0, 0, state: _loop(frames: 4 * _rate));
      expect(anchors.next(session: 1)!.tracks[0]!.lapMicros, 4 * _second);
      at(0, 0, state: _loop(frames: 4 * _rate, reversed: true));
      expect(anchors.next(session: 1)!.tracks[0]!.reversed, isTrue);
    });

    test('says a take once it is a loop, and that a loop is gone', () {
      at(0, .2, state: _loop(track: TrackState.recording));
      expect(anchors.next(session: 1)!.tracks, isEmpty);
      at(0, .2);
      expect(anchors.next(session: 1)!.tracks.keys, [0]);
      anchors.follow(const LooperState(), const Playhead(), at: 0);
      final said = anchors.next(session: 1)!;
      expect(said.tracks, isEmpty);
      expect(said.loop, isNull);
    });

    test('says everything again for another session', () {
      at(0, 0);
      anchors.next(session: 1);
      expect(anchors.next(session: 2), isNotNull);
      expect(anchors.next(session: 2), isNull);
    });
  });
}
