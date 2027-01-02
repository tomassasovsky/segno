import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  TrackInfo track({
    TrackState state = TrackState.playing,
    bool muted = false,
    bool parked = false,
  }) => TrackInfo(
    name: 'Voice',
    state: state,
    gain: 1,
    pan: 0,
    muted: muted,
    parked: parked,
    inputs: const [],
    locked: false,
    looks: const [],
  );

  group(TrackInfo, () {
    test('tells a mute of the player from the silence of Stop', () {
      expect(track().isMutedByPlayer, isFalse);
      expect(track(muted: true).isMutedByPlayer, isTrue);
      expect(track(muted: true, parked: true).isMutedByPlayer, isFalse);
    });

    test('can be muted while it has a loop and does not record', () {
      expect([
        for (final state in TrackState.values)
          if (track(state: state).canMute) state,
      ], unorderedEquals([TrackState.playing, TrackState.stopped]));
    });
  });

  group(ListenInfo, () {
    ListenInfo soloed(List<bool> solos) => ListenInfo([
      for (final solo in solos)
        TrackListen(solo: solo, through: MonitorThrough.off),
    ]);

    test('silences nothing while no track plays alone', () {
      expect(soloed([false, false]).silences(0), isFalse);
    });

    test('silences every track but the ones that play alone', () {
      final listen = soloed([true, false, true]);

      expect(
        [for (var at = 0; at < 3; at++) listen.silences(at)],
        [false, true, false],
      );
      // A track it does not know is none of those.
      expect(listen.silences(3), isTrue);
    });
  });
}
