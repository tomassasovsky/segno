import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';

void main() {
  group('LooperState', () {
    test('isPlaying reads the tracks, not the open device', () {
      const open = TransportState(deviceRunning: true);
      expect(const LooperState(transport: open).isPlaying, isFalse);
      expect(
        const LooperState(
          tracks: [Track(state: TrackState.stopped, lengthFrames: 10)],
          transport: open,
        ).isPlaying,
        isFalse,
      );
      for (final state in const [
        TrackState.playing,
        TrackState.recording,
        TrackState.overdubbing,
      ]) {
        expect(
          LooperState(tracks: [Track(state: state, lengthFrames: 10)])
              .isPlaying,
          isTrue,
          reason: '$state',
        );
      }
    });

    test('a track that waits to start is in play, and one that waits to stop '
        'still is (SEG-201)', () {
      const starting = Track(
        state: TrackState.stopped,
        wait: TrackWait.start,
        lengthFrames: 10,
      );
      const ending = Track(
        channel: 1,
        state: TrackState.playing,
        wait: TrackWait.end,
        lengthFrames: 10,
      );
      const stopped = Track(
        channel: 2,
        state: TrackState.stopped,
        lengthFrames: 10,
      );
      expect(starting.isActive, isTrue);
      expect(ending.isActive, isTrue);
      expect(stopped.isActive, isFalse);
      expect(const Track(state: TrackState.recording).isActive, isTrue);
      expect(const LooperState(tracks: [starting]).isPlaying, isTrue);

      const state = LooperState(tracks: [starting, ending, stopped]);
      expect(state.othersHeard(0), isTrue);
      expect(state.othersHeard(1), isTrue);
      expect(const LooperState(tracks: [starting]).othersHeard(0), isFalse);
      expect(
        const LooperState(
          tracks: [
            stopped,
            Track(
              channel: 1,
              state: TrackState.playing,
              muted: true,
              lengthFrames: 10,
            ),
          ],
        ).othersHeard(2),
        isFalse,
      );
    });

    test('a Play calls off a waiting start, and the request behind a section '
        'that sounds', () {
      const state = LooperState(
        transport: TransportState(looperMode: LooperMode.song),
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 10),
          Track(channel: 1, state: TrackState.stopped, lengthFrames: 10),
        ],
      );
      expect(state.playCallsOff(0), isTrue);
      expect(state.playCallsOff(1), isFalse);
      const multi = LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 10),
          Track(
            channel: 1,
            state: TrackState.stopped,
            wait: TrackWait.start,
            lengthFrames: 10,
          ),
        ],
      );
      expect(multi.playCallsOff(0), isFalse);
      expect(multi.playCallsOff(1), isTrue);
    });

    test('defaults to all outputs enabled', () {
      const state = LooperState();
      expect(state.outputEnabledMask, 0xFFFFFFFF);
      expect(state.isOutputEnabled(0), isTrue);
      expect(state.isOutputEnabled(7), isTrue);
    });

    test('isOutputEnabled reads the gate bit (beyond-range reads enabled)', () {
      const state = LooperState(outputEnabledMask: 0x1); // only output 0 on
      expect(state.isOutputEnabled(0), isTrue);
      expect(state.isOutputEnabled(1), isFalse);
      // A negative / out-of-range index never reports "disabled".
      expect(state.isOutputEnabled(-1), isTrue);
    });

    test('outputEnabledMask participates in equality (props rigor)', () {
      const a = LooperState();
      const b = LooperState(outputEnabledMask: 0x1);
      expect(a, isNot(equals(b)));
      expect(a, equals(const LooperState()));
      expect(a.hashCode, const LooperState().hashCode);
    });

    test('output chain fields default and participate in equality', () {
      const state = LooperState();
      expect(state.outputEffects(0), isEmpty);
      expect(state.outputChainEnabled(0), isTrue);

      expect(
        state,
        isNot(
          const LooperState(
            outputChains: {0: FxChainEnvelope(chainEnabled: false)},
          ),
        ),
      );
      expect(
        state,
        isNot(
          LooperState(
            outputChains: {
              0: FxChainEnvelope(
                entries: [BuiltInEffect(type: TrackEffectType.reverb)],
              ),
            },
          ),
        ),
      );
      // Keyed by destination: the same chain on another destination is a
      // different rig, which is the whole reason this is a map.
      expect(
        const LooperState(
          outputChains: {0: FxChainEnvelope(chainEnabled: false)},
        ),
        isNot(
          const LooperState(
            outputChains: {1: FxChainEnvelope(chainEnabled: false)},
          ),
        ),
      );
    });
  });

  group('isSection (#1323)', () {
    LooperState rig(
      LooperMode mode, {
      Track crown = const Track(lengthFrames: 100),
    }) => LooperState(
      transport: TransportState(
        looperMode: mode,
        primaryTrack: 0,
        primaryDesignation: 0,
      ),
      tracks: [crown, const Track(channel: 1, lengthFrames: 100)],
    );

    test('every Song track is a section', () {
      expect(rig(LooperMode.song).isSection(0), isTrue);
      expect(rig(LooperMode.song).isSection(1), isTrue);
    });

    test("Band's sections are the tracks that are not rhythm tracks, "
        'recorded or not (SEG-203)', () {
      expect(rig(LooperMode.band).isSection(0), isFalse);
      expect(rig(LooperMode.band).isSection(1), isTrue);
      expect(rig(LooperMode.band, crown: const Track()).isSection(1), isTrue);
      const two = LooperState(
        transport: TransportState(
          looperMode: LooperMode.band,
          primaryTrack: 2,
          primaryDesignation: 2,
          rhythmTracks: {0, 3},
        ),
      );
      expect(
        [for (var c = 0; c < 4; c++) two.isSection(c)],
        [false, true, true, false],
      );
    });

    test('a first take starts at the loop top on every Band section, and on '
        'a track fitted to a one-loop timing track', () {
      LooperState on(LooperMode mode, {int timing = 0}) => LooperState(
        transport: TransportState(
          looperMode: mode,
          primaryTrack: 0,
          masterLengthFrames: 100,
          rhythmTracks: const {0, 1},
        ),
        tracks: [
          Track(lengthFrames: timing),
          const Track(channel: 1),
          const Track(channel: 2),
        ],
      );
      List<bool> starts(LooperState state) => [
        for (var c = 0; c < 3; c++) state.takeStartsAtLoopTop(c),
      ];
      expect(starts(on(LooperMode.band)), [false, false, true]);
      expect(starts(on(LooperMode.band, timing: 100)), [false, true, true]);
      expect(starts(on(LooperMode.band, timing: 200)), [false, false, true]);
      expect(starts(on(LooperMode.sync, timing: 100)), [false, true, true]);
      expect(starts(on(LooperMode.multi, timing: 100)), [false, false, false]);
    });

    test('a press ends a take in overdub under rec/dub, unless its length '
        'is set (SEG-317)', () {
      List<bool> overdubs(LooperMode mode, {bool recDub = true}) {
        final state = LooperState(
          transport: TransportState(
            looperMode: mode,
            recDub: recDub,
            primaryTrack: 1,
            primaryDesignation: 0,
          ),
        );
        return [for (var c = 0; c < 2; c++) state.pressEndsInOverdub(c)];
      }

      expect(overdubs(LooperMode.multi), [false, false]);
      expect(overdubs(LooperMode.sync), [false, true]);
      expect(overdubs(LooperMode.band), [false, true]);
      expect(overdubs(LooperMode.song), [true, true]);
      expect(overdubs(LooperMode.free), [true, true]);
      expect(overdubs(LooperMode.sync, recDub: false), [false, false]);
    });

    test('no other mode has sections', () {
      for (final mode in [LooperMode.multi, LooperMode.sync, LooperMode.free]) {
        expect(rig(mode).isSection(1), isFalse);
      }
    });
  });

  group('sectionToStart (#1323)', () {
    LooperState rig({int last = -1}) => LooperState(
      transport: TransportState(
        looperMode: LooperMode.song,
        songLastSection: last,
      ),
    );
    const muted = Track(
      channel: 1,
      state: TrackState.stopped,
      lengthFrames: 100,
      muted: true,
    );
    const stopped = Track(
      channel: 2,
      state: TrackState.stopped,
      lengthFrames: 100,
    );
    const other = Track(
      channel: 3,
      state: TrackState.stopped,
      lengthFrames: 100,
    );

    test('prefers the sounding section', () {
      expect(
        rig(last: 2).sectionToStart([
          stopped,
          const Track(channel: 3, lengthFrames: 100, state: TrackState.playing),
        ]),
        3,
      );
    });

    test(
      'keeps a section recording its first take, though it has no content',
      () {
        const taking = LooperState(
          transport: TransportState(looperMode: LooperMode.song),
          tracks: [
            Track(state: TrackState.recording),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 100),
          ],
        );
        expect(
          taking.sectionToStart(const [
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 100),
          ]),
          0,
        );
      },
    );

    test('with every section muted, keeps the same preference among them', () {
      const running = Track(
        channel: 4,
        state: TrackState.playing,
        lengthFrames: 100,
        muted: true,
      );
      expect(rig().sectionToStart([muted, running]), 4);
      const otherMuted = Track(
        channel: 5,
        state: TrackState.stopped,
        lengthFrames: 100,
        muted: true,
      );
      expect(rig(last: 5).sectionToStart([muted, otherMuted]), 5);
    });

    test('passes over a sounding section that is muted', () {
      expect(
        rig().sectionToStart([
          const Track(
            channel: 1,
            state: TrackState.playing,
            lengthFrames: 100,
            muted: true,
          ),
          stopped,
        ]),
        2,
      );
    });

    test('else the last one that is not muted, else the first audible, else '
        'the first', () {
      expect(rig(last: 3).sectionToStart([muted, stopped, other]), 3);
      expect(rig(last: 1).sectionToStart([muted, stopped, other]), 2);
      expect(rig().sectionToStart([muted]), 1);
      expect(rig().sectionToStart(const [Track(channel: 4)]), isNull);
    });
  });

  group('songWaitingSection (#1077, #1323)', () {
    LooperState rig({
      LooperMode mode = LooperMode.song,
      int queued = 1,
      TrackState state = TrackState.stopped,
      int length = 100,
      bool record = false,
    }) => LooperState(
      transport: TransportState(
        looperMode: mode,
        songQueuedTrack: queued,
        songQueueRecord: record,
      ),
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 100),
        Track(channel: 1, state: state, lengthFrames: length),
      ],
    );

    test('names a waiting section with a take', () {
      expect(rig().songWaitingSection, 1);
    });

    test('names a waiting Band section', () {
      expect(rig(mode: LooperMode.band).songWaitingSection, 1);
    });

    test('names an empty section waiting to record', () {
      expect(
        rig(
          state: TrackState.empty,
          length: 0,
          record: true,
        ).songWaitingSection,
        1,
      );
    });

    test('is null outside Song and Band, without a queue, out of range, on '
        'an empty track waiting to play or on a capturing track', () {
      expect(rig(mode: LooperMode.multi).songWaitingSection, isNull);
      expect(rig(mode: LooperMode.free).songWaitingSection, isNull);
      expect(rig(queued: -1).songWaitingSection, isNull);
      expect(rig(queued: 5).songWaitingSection, isNull);
      expect(
        rig(state: TrackState.empty, length: 0).songWaitingSection,
        isNull,
      );
      expect(
        rig(state: TrackState.recording, record: true).songWaitingSection,
        isNull,
      );
    });
  });

  group('loopBpm', () {
    LooperState state({
      TrackState track = TrackState.playing,
      LooperMode mode = LooperMode.multi,
      int beats = 4,
    }) => LooperState(
      status: const EngineStatus(sampleRate: 48000),
      transport: TransportState(
        tempoBpm: 120,
        masterLengthFrames: 86400,
        loopBeats: beats,
        looperMode: mode,
      ),
      tracks: [Track(state: track)],
    );

    test("is the playing loop's own tempo", () {
      expect(state().loopBpm, closeTo(133.333, .001));
      expect(state(mode: LooperMode.sync).loopBpm, closeTo(133.333, .001));
    });

    test('is null where the effects follow the song tempo', () {
      expect(state(track: TrackState.stopped).loopBpm, isNull);
      expect(state(beats: 0).loopBpm, isNull);
      expect(state(mode: LooperMode.free).loopBpm, isNull);
      expect(state(mode: LooperMode.song).loopBpm, isNull);
      expect(const LooperState().loopBpm, isNull);
    });
  });
}
