import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// Direct unit tests for the control-surface invariant spec: each rule is
/// exercised with a satisfied and a violated synthetic context. The sequence
/// fuzzer (test/fuzz/) checks the same predicates against the real engine;
/// these pin the predicates themselves.
void main() {
  PedalStateFrame frame({
    List<PedalTrackLed>? leds,
    PedalMode mode = PedalMode.rec,
    int loopLengthMicros = 0,
    int selectedTrack = 0,
    int activeBank = 0,
  }) => PedalStateFrame(
    globalColor: GlobalColor.off,
    trackLeds:
        leds ?? List.filled(PedalStateFrame.trackCount, PedalTrackLed.off),
    activeBank: activeBank,
    selectedTrack: selectedTrack,
    mode: mode,
    loopLengthMicros: loopLengthMicros,
    clearFadeActive: false,
  );

  List<PedalTrackLed> ledsWith(int channel, PedalTrackLed led) => [
    for (var i = 0; i < PedalStateFrame.trackCount; i++)
      if (i == channel) led else PedalTrackLed.off,
  ];

  LooperState looper({List<Track>? tracks, int masterLengthFrames = 0}) =>
      LooperState(
        transport: TransportState(
          deviceRunning: true,
          masterLengthFrames: masterLengthFrames,
        ),
        tracks: tracks ?? [for (var i = 0; i < 8; i++) Track(channel: i)],
      );

  List<Track> tracksWith(Track track) => [
    for (var i = 0; i < 8; i++)
      if (i == track.channel) track else Track(channel: i),
  ];

  String? violation(ControlContext c, String name) {
    final hits = checkControlInvariants(c)
        .where((v) => v.startsWith('$name:'))
        .toList();
    return hits.isEmpty ? null : hits.first;
  }

  group('depths-sane', () {
    test('rejects an EMPTY track with residual length', () {
      final c = ControlContext(
        looper: looper(tracks: tracksWith(const Track(lengthFrames: 100))),
        overlay: const ControlState(),
        frame: frame(),
      );
      expect(violation(c, 'depths-sane'), isNotNull);
    });

    test('accepts a clean empty looper', () {
      final c = ControlContext(
        looper: looper(),
        overlay: const ControlState(),
        frame: frame(),
      );
      expect(violation(c, 'depths-sane'), isNull);
    });
  });

  group('cursor-and-bank-in-range', () {
    test('rejects an out-of-range cursor and bank', () {
      // The wire frame asserts its own ranges, so an out-of-range OVERLAY is
      // paired with an in-range frame (frame-mirrors-overlay flags that too,
      // but this rule must fire on the overlay itself).
      final badCursor = ControlContext(
        looper: looper(),
        overlay: const ControlState(cursor: 9),
        frame: frame(),
      );
      expect(violation(badCursor, 'cursor-and-bank-in-range'), isNotNull);

      final badBank = ControlContext(
        looper: looper(),
        overlay: const ControlState(activeBank: 2),
        frame: frame(),
      );
      expect(violation(badBank, 'cursor-and-bank-in-range'), isNotNull);
    });

    test('accepts a bank-B cursor', () {
      final c = ControlContext(
        looper: looper(),
        overlay: const ControlState(cursor: 5, activeBank: 1, trackBank: 1),
        frame: frame(selectedTrack: 5, activeBank: 1),
      );
      expect(violation(c, 'cursor-and-bank-in-range'), isNull);
    });
  });

  group('bank-in-view-is-the-modes-own', () {
    ControlContext on(ControlState overlay) =>
        ControlContext(looper: looper(), overlay: overlay, frame: frame());
    const name = 'bank-in-view-is-the-modes-own';

    test('Record and Mute show the track bank', () {
      for (final mode in [InteractionMode.record, InteractionMode.mute]) {
        expect(
          violation(on(ControlState(mode: mode, activeBank: 1)), name),
          isNotNull,
        );
        expect(
          violation(
            on(ControlState(mode: mode, activeBank: 1, trackBank: 1)),
            name,
          ),
          isNull,
        );
      }
    });

    test('Custom shows its own bank; a tool pages freely', () {
      const custom = ControlState(mode: InteractionMode.custom, trackBank: 1);
      expect(violation(on(custom), name), isNull);
      expect(violation(on(custom.copyWith(activeBank: 1)), name), isNotNull);
      const fade = ControlState(mode: InteractionMode.fade, activeBank: 1);
      expect(violation(on(fade), name), isNull);
    });
  });

  group('frame-mirrors-overlay', () {
    test('rejects a frame whose cursor / bank / mode diverge', () {
      final cursor = ControlContext(
        looper: looper(),
        overlay: const ControlState(cursor: 2),
        frame: frame(), // selectedTrack: 0
      );
      expect(violation(cursor, 'frame-mirrors-overlay'), isNotNull);

      final bank = ControlContext(
        looper: looper(),
        overlay: const ControlState(activeBank: 1),
        frame: frame(), // activeBank: 0
      );
      expect(violation(bank, 'frame-mirrors-overlay'), isNotNull);

      final mode = ControlContext(
        looper: looper(),
        overlay: const ControlState(mode: InteractionMode.mute),
        frame: frame(), // mode: rec
      );
      expect(violation(mode, 'frame-mirrors-overlay'), isNotNull);

      // FX must project as its OWN wire mode, never fall back to rec.
      final fx = ControlContext(
        looper: looper(),
        overlay: const ControlState(mode: InteractionMode.fx),
        frame: frame(), // mode: rec
      );
      expect(violation(fx, 'frame-mirrors-overlay'), isNotNull);
    });

    test('accepts an FX overlay mirrored by an FX frame', () {
      final c = ControlContext(
        looper: looper(),
        overlay: const ControlState(mode: InteractionMode.fx),
        frame: frame(
          mode: PedalMode.fx,
          leds: List.filled(PedalStateFrame.trackCount, PedalTrackLed.blue),
        ),
      );
      expect(violation(c, 'frame-mirrors-overlay'), isNull);
    });

    test('accepts a mirrored frame', () {
      final c = ControlContext(
        looper: looper(),
        overlay: const ControlState(mode: InteractionMode.mute, cursor: 4),
        frame: frame(mode: PedalMode.play, selectedTrack: 4, activeBank: 1),
      );
      // The overlay's activeBank defaults to 0 while its cursor is 4 — set it.
      final aligned = ControlContext(
        looper: c.looper,
        overlay: const ControlState(
          mode: InteractionMode.mute,
          cursor: 4,
          activeBank: 1,
          trackBank: 1,
        ),
        frame: c.frame,
      );
      expect(violation(aligned, 'frame-mirrors-overlay'), isNull);
    });
  });

  group('stored-intent-playable', () {
    test('rejects stored sets referencing an empty track', () {
      final excluded = ControlContext(
        looper: looper(),
        overlay: const ControlState(excluded: {2}),
        frame: frame(),
      );
      expect(violation(excluded, 'stored-intent-playable'), isNotNull);

      final resume = ControlContext(
        looper: looper(),
        overlay: const ControlState(parkedResume: {5}),
        frame: frame(),
      );
      expect(violation(resume, 'stored-intent-playable'), isNotNull);
    });

    test('accepts sets over content tracks', () {
      final c = ControlContext(
        looper: looper(
          tracks: tracksWith(
            const Track(
              channel: 2,
              state: TrackState.stopped,
              lengthFrames: 100,
            ),
          ),
          masterLengthFrames: 100,
        ),
        overlay: const ControlState(parkedResume: {2}),
        frame: frame(loopLengthMicros: 1000),
      );
      expect(violation(c, 'stored-intent-playable'), isNull);
    });
  });

  group('LED rules', () {
    test('empty-track-dark: a lit EMPTY track violates (cursor excepted)', () {
      final lit = ControlContext(
        looper: looper(),
        overlay: const ControlState(),
        frame: frame(leds: ledsWith(3, PedalTrackLed.green)),
      );
      expect(violation(lit, 'empty-track-dark'), isNotNull);

      // The Rec-mode cursor LED is red on an empty track by design.
      final cursor = ControlContext(
        looper: looper(),
        overlay: const ControlState(),
        frame: frame(leds: ledsWith(0, PedalTrackLed.red)),
      );
      expect(violation(cursor, 'empty-track-dark'), isNull);
    });

    test('muted-dark-in-mute: a lit muted track violates', () {
      final c = ControlContext(
        looper: looper(
          tracks: tracksWith(
            const Track(
              state: TrackState.playing,
              lengthFrames: 100,
              muted: true,
            ),
          ),
          masterLengthFrames: 100,
        ),
        overlay: const ControlState(mode: InteractionMode.mute),
        frame: frame(
          leds: ledsWith(0, PedalTrackLed.green),
          mode: PedalMode.play,
          loopLengthMicros: 1000,
        ),
      );
      expect(violation(c, 'muted-dark-in-mute'), isNotNull);
    });

    test('sounding-unexcluded-green: dark-but-sounding violates', () {
      final c = ControlContext(
        looper: looper(
          tracks: tracksWith(
            const Track(state: TrackState.playing, lengthFrames: 100),
          ),
          masterLengthFrames: 100,
        ),
        overlay: const ControlState(mode: InteractionMode.mute),
        frame: frame(mode: PedalMode.play, loopLengthMicros: 1000),
      );
      expect(violation(c, 'sounding-unexcluded-green'), isNotNull);
    });

    test(
      'sounding-unexcluded-green: an excluded sounding track may be dark',
      () {
        final c = ControlContext(
          looper: looper(
            tracks: tracksWith(
              const Track(state: TrackState.playing, lengthFrames: 100),
            ),
            masterLengthFrames: 100,
          ),
          overlay: const ControlState(
            mode: InteractionMode.mute,
            excluded: {0},
          ),
          frame: frame(mode: PedalMode.play, loopLengthMicros: 1000),
        );
        expect(violation(c, 'sounding-unexcluded-green'), isNull);
      },
    );

    test('parked-preview-matches-resume: LEDs must preview the resume set', () {
      LooperState parked() => looper(
        tracks: tracksWith(
          const Track(state: TrackState.stopped, lengthFrames: 100),
        ),
        masterLengthFrames: 100,
      );
      // Resume member dark: violation.
      final dark = ControlContext(
        looper: parked(),
        overlay: const ControlState(
          mode: InteractionMode.mute,
          parkedResume: {0},
        ),
        frame: frame(mode: PedalMode.play, loopLengthMicros: 1000),
      );
      expect(violation(dark, 'parked-preview-matches-resume'), isNotNull);

      // Non-member lit: violation.
      final lit = ControlContext(
        looper: parked(),
        overlay: const ControlState(mode: InteractionMode.mute),
        frame: frame(
          leds: ledsWith(0, PedalTrackLed.green),
          mode: PedalMode.play,
          loopLengthMicros: 1000,
        ),
      );
      expect(violation(lit, 'parked-preview-matches-resume'), isNotNull);

      // Member lit green: holds.
      final ok = ControlContext(
        looper: parked(),
        overlay: const ControlState(
          mode: InteractionMode.mute,
          parkedResume: {0},
        ),
        frame: frame(
          leds: ledsWith(0, PedalTrackLed.green),
          mode: PedalMode.play,
          loopLengthMicros: 1000,
        ),
      );
      expect(violation(ok, 'parked-preview-matches-resume'), isNull);
    });

    test('fx-led-mirrors-what-the-switch-drives: a dark LED over an engaged '
        'chain violates', () {
      final c = ControlContext(
        looper: looper(),
        overlay: const ControlState(mode: InteractionMode.fx),
        frame: frame(mode: PedalMode.fx), // all dark, all chains engaged
      );
      expect(violation(c, 'fx-led-mirrors-what-the-switch-drives'), isNotNull);
    });

    test('fx-led-mirrors-what-the-switch-drives: a lit LED over a bypassed '
        'chain violates', () {
      final c = ControlContext(
        looper: looper(
          tracks: tracksWith(const Track(channel: 2, chainEnabled: false)),
        ),
        overlay: const ControlState(mode: InteractionMode.fx),
        frame: frame(
          mode: PedalMode.fx,
          leds: List.filled(PedalStateFrame.trackCount, PedalTrackLed.blue),
        ),
      );
      expect(violation(c, 'fx-led-mirrors-what-the-switch-drives'), isNotNull);
    });

    test(
      'fx-led-mirrors-what-the-switch-drives: a BOUND switch is judged by its '
      'own target, not by the channel it sits on',
      () {
        // Channel 0's own chain is engaged, and the LED is dark — a violation
        // for an unbound switch. Bound to something that is OFF, dark is the
        // only correct reading: the switch does not drive this channel.
        final c = ControlContext(
          looper: looper(),
          overlay: const ControlState(mode: InteractionMode.fx),
          frame: frame(
            mode: PedalMode.fx,
            // Only channel 0 is bound; the rest still mirror their own
            // engaged chains, which is the half of the rule that stands.
            leds: [
              for (var i = 0; i < PedalStateFrame.trackCount; i++)
                if (i == 0) PedalTrackLed.off else PedalTrackLed.blue,
            ],
          ),
          boundChains: const {0: false},
        );
        expect(violation(c, 'fx-led-mirrors-what-the-switch-drives'), isNull);

        // And a stale binding — present, unresolvable — must read dark too.
        expect(
          violation(
            ControlContext(
              looper: looper(),
              overlay: const ControlState(mode: InteractionMode.fx),
              frame: frame(
                mode: PedalMode.fx,
                leds: List.filled(
                  PedalStateFrame.trackCount,
                  PedalTrackLed.blue,
                ),
              ),
              boundChains: const {0: null},
            ),
            'fx-led-mirrors-what-the-switch-drives',
          ),
          isNotNull,
        );
      },
    );

    test('fx-led-mirrors-what-the-switch-drives: blue-for-engaged, '
        'dark-for-bypassed holds', () {
      final c = ControlContext(
        looper: looper(
          tracks: tracksWith(const Track(channel: 2, chainEnabled: false)),
        ),
        overlay: const ControlState(mode: InteractionMode.fx),
        frame: frame(
          mode: PedalMode.fx,
          leds: [
            for (var i = 0; i < PedalStateFrame.trackCount; i++)
              if (i == 2) PedalTrackLed.off else PedalTrackLed.blue,
          ],
        ),
      );
      expect(violation(c, 'fx-led-mirrors-what-the-switch-drives'), isNull);
      // ...and empty-track-dark stands aside in FX mode (every track here is
      // empty, yet seven LEDs are lit).
      expect(violation(c, 'empty-track-dark'), isNull);
    });

    test('capturing-red-in-rec: a dark capturing track violates', () {
      final c = ControlContext(
        looper: looper(
          tracks: tracksWith(
            const Track(channel: 3, state: TrackState.recording),
          ),
        ),
        overlay: const ControlState(),
        frame: frame(),
      );
      expect(violation(c, 'capturing-red-in-rec'), isNotNull);
    });
  });

  group('ring-length-iff-loops', () {
    test('needs BOTH content and a grid', () {
      // Content + grid but a dark ring: violation.
      final dark = ControlContext(
        looper: looper(
          tracks: tracksWith(
            const Track(state: TrackState.playing, lengthFrames: 100),
          ),
          masterLengthFrames: 100,
        ),
        overlay: const ControlState(),
        frame: frame(),
      );
      expect(violation(dark, 'ring-length-iff-loops'), isNotNull);

      // A defining recording (capturing, no grid yet) with a dark ring: fine.
      final defining = ControlContext(
        looper: looper(
          tracks: tracksWith(const Track(state: TrackState.recording)),
        ),
        overlay: const ControlState(),
        frame: frame(leds: ledsWith(0, PedalTrackLed.red)),
      );
      expect(violation(defining, 'ring-length-iff-loops'), isNull);

      // An undone-to-empty ghost grid (master kept, zero content) must not
      // render a ring either.
      final ghost = ControlContext(
        looper: looper(masterLengthFrames: 100),
        overlay: const ControlState(),
        frame: frame(loopLengthMicros: 1000),
      );
      expect(violation(ghost, 'ring-length-iff-loops'), isNotNull);
    });
  });

  group('debugControlInvariantsHold', () {
    test('throws with every violation listed, returns true when clean', () {
      final broken = ControlContext(
        looper: looper(tracks: tracksWith(const Track(lengthFrames: 100))),
        overlay: const ControlState(),
        frame: frame(),
      );
      expect(
        () => debugControlInvariantsHold(broken),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('depths-sane'),
          ),
        ),
      );

      final clean = ControlContext(
        looper: looper(),
        overlay: const ControlState(),
        frame: frame(),
      );
      expect(debugControlInvariantsHold(clean), isTrue);
    });
  });

  group('song-queue-mirrors-engine', () {
    LooperState song({
      int queued = 1,
      double progress = 0.5,
      bool record = false,
    }) => LooperState(
      transport: TransportState(
        deviceRunning: true,
        looperMode: LooperMode.song,
        songQueuedTrack: queued,
        songQueueProgress: progress,
        songQueueRecord: record,
      ),
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 100),
        const Track(channel: 1, state: TrackState.stopped, lengthFrames: 100),
        for (var i = 2; i < 8; i++) Track(channel: i),
      ],
    );
    List<PedalTrackLed> leds(PedalTrackLed waiting) => [
      PedalTrackLed.red, // the cursor
      waiting,
      for (var i = 2; i < 8; i++) PedalTrackLed.off,
    ];
    final lit =
        1 << PedalButton.track1.index |
        1 << PedalButton.track2.index |
        1 << PedalButton.mode.index;
    const record = ControlState();

    test('accepts the engine queue on its pill', () {
      final c = ControlContext(
        looper: song(),
        overlay: record,
        frame: frame(leds: leds(PedalTrackLed.green)).copyWith(
          activeButtonMask: lit,
          queuedButton: PedalButton.track2,
          queuedProgress: 127,
        ),
      );
      expect(violation(c, 'song-queue-mirrors-engine'), isNull);
    });

    test('a waiting Record reads red, not green', () {
      ControlContext context(PedalTrackLed waiting) => ControlContext(
        looper: song(record: true),
        overlay: record,
        frame: frame(leds: leds(waiting)).copyWith(
          activeButtonMask: lit,
          queuedButton: PedalButton.track2,
          queuedProgress: 127,
        ),
      );
      expect(
        violation(context(PedalTrackLed.red), 'song-queue-mirrors-engine'),
        isNull,
      );
      expect(
        violation(context(PedalTrackLed.green), 'song-queue-mirrors-engine'),
        isNotNull,
      );
    });

    test('rejects a fill the engine did not report', () {
      final c = ControlContext(
        looper: song(),
        overlay: record,
        frame: frame(leds: leds(PedalTrackLed.green)).copyWith(
          activeButtonMask: lit,
          queuedButton: PedalButton.track2,
          queuedProgress: 200,
        ),
      );
      expect(violation(c, 'song-queue-mirrors-engine'), isNotNull);
    });

    test('rejects a missing, dark or invented queue', () {
      final missing = ControlContext(
        looper: song(),
        overlay: record,
        frame: frame(leds: leds(PedalTrackLed.green)),
      );
      expect(violation(missing, 'song-queue-mirrors-engine'), isNotNull);
      final dark = ControlContext(
        looper: song(),
        overlay: record,
        frame: frame(leds: leds(PedalTrackLed.green))
            .copyWith(queuedButton: PedalButton.track2, queuedProgress: 127),
      );
      expect(violation(dark, 'song-queue-mirrors-engine'), isNotNull);
      final invented = ControlContext(
        looper: song(queued: -1, progress: 0),
        overlay: record,
        frame: frame(leds: leds(PedalTrackLed.green)).copyWith(
          activeButtonMask: lit,
          queuedButton: PedalButton.track2,
          queuedProgress: 10,
        ),
      );
      expect(violation(invented, 'song-queue-mirrors-engine'), isNotNull);
    });

    test('Mute mode shows no queue', () {
      const mute = ControlState(mode: InteractionMode.mute);
      final none = ControlContext(
        looper: song(),
        overlay: mute,
        frame: frame(leds: leds(PedalTrackLed.green), mode: PedalMode.play),
      );
      expect(violation(none, 'song-queue-mirrors-engine'), isNull);
      final shown = ControlContext(
        looper: song(),
        overlay: mute,
        frame: frame(leds: leds(PedalTrackLed.green), mode: PedalMode.play)
            .copyWith(
              activeButtonMask: lit,
              queuedButton: PedalButton.track2,
              queuedProgress: 127,
            ),
      );
      expect(violation(shown, 'song-queue-mirrors-engine'), isNotNull);
    });
  });

  group('transition rules in Song (#1077)', () {
    LooperState rig(LooperMode mode, List<TrackState> states) => LooperState(
      transport: TransportState(deviceRunning: true, looperMode: mode),
      tracks: [
        for (var i = 0; i < states.length; i++)
          Track(channel: i, state: states[i], lengthFrames: 100),
      ],
    );
    const held = [TrackState.stopped, TrackState.stopped, TrackState.stopped];
    const one = [TrackState.stopped, TrackState.recording, TrackState.stopped];
    const all = [TrackState.playing, TrackState.recording, TrackState.playing];
    const take = [TrackState.playing, TrackState.recording, TrackState.stopped];

    test('Song wakes only the started section, and is no unpark breach', () {
      final violations = checkControlTransitionRules(
        LooperTransition(
          pre: rig(LooperMode.song, held),
          post: rig(LooperMode.song, one),
        ),
      );
      expect(violations, isEmpty);
    });

    test('Song flags a start that wakes several sections', () {
      final violations = checkControlTransitionRules(
        LooperTransition(
          pre: rig(LooperMode.song, held),
          post: rig(LooperMode.song, all),
        ),
      );
      expect(violations.single, startsWith('song-start-one-section:'));
    });

    test('a take committed beside the started section is not counted', () {
      final violations = checkControlTransitionRules(
        LooperTransition(
          pre: rig(LooperMode.song, held),
          post: rig(LooperMode.song, take),
        ),
      );
      expect(violations, isEmpty);
    });

    test('Multi still requires the whole loop to resume', () {
      final violations = checkControlTransitionRules(
        LooperTransition(
          pre: rig(LooperMode.multi, held),
          post: rig(LooperMode.multi, one),
        ),
      );
      expect(violations.single, startsWith('unpark-on-start:'));
    });
  });
}
