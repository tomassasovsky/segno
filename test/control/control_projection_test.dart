import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/model/interaction_mode.dart';

import '../helpers/pedal_lights.dart';

LooperState _stateWith(
  List<Track> tracks, {
  int masterLengthFrames = 48000,
  int sampleRate = 48000,
}) => LooperState(
  transport: TransportState(
    deviceRunning: true,
    masterLengthFrames: masterLengthFrames,
  ),
  tracks: tracks,
  status: EngineStatus(sampleRate: sampleRate),
);

List<Track> _tracksWith(List<Track> overrides) => [
  for (var i = 0; i < 8; i++)
    overrides.firstWhere(
      (t) => t.channel == i,
      orElse: () => Track(channel: i),
    ),
];

void main() {
  group('isParked', () {
    test('false with no content at all', () {
      expect(isParked(_stateWith(_tracksWith(const []))), isFalse);
    });

    test('true when content exists but nothing runs', () {
      expect(
        isParked(
          _stateWith(
            _tracksWith(const [
              Track(state: TrackState.stopped, lengthFrames: 48000),
            ]),
          ),
        ),
        isTrue,
      );
    });

    test('false while any content track runs — even muted', () {
      // Mute-ignored: keyboard-muting every track does NOT park.
      expect(
        isParked(
          _stateWith(
            _tracksWith(const [
              Track(
                state: TrackState.playing,
                muted: true,
                lengthFrames: 48000,
              ),
            ]),
          ),
        ),
        isFalse,
      );
    });
  });

  group('canResume', () {
    const stopped = Track(state: TrackState.stopped, lengthFrames: 48000);

    LooperState state(
      List<Track> tracks, {
      LooperMode mode = LooperMode.multi,
      bool countingIn = false,
    }) => LooperState(
      transport: TransportState(
        deviceRunning: true,
        looperMode: mode,
        countingIn: countingIn,
      ),
      tracks: _tracksWith(tracks),
    );

    test('true for a stopped rig with a take', () {
      expect(canResume(state(const [stopped]), takeLocked: false), isTrue);
    });

    test('false with no take, and while one runs', () {
      expect(canResume(state(const []), takeLocked: false), isFalse);
      expect(
        canResume(
          state(const [
            stopped,
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ]),
          takeLocked: false,
        ),
        isFalse,
      );
    });

    test('false while takes are locked', () {
      expect(canResume(state(const [stopped]), takeLocked: true), isFalse);
    });

    test('false while a count-in or a launch is on its way', () {
      expect(
        canResume(state(const [stopped], countingIn: true), takeLocked: false),
        isFalse,
      );
      expect(
        canResume(
          state(const [
            Track(
              state: TrackState.stopped,
              lengthFrames: 48000,
              pendingLaunch: PendingLaunchAction.play,
            ),
          ]),
          takeLocked: false,
        ),
        isFalse,
      );
    });

    test('false while Song records a section, which only Song plays alone', () {
      const tracks = [stopped, Track(channel: 1, state: TrackState.recording)];
      expect(
        canResume(state(tracks, mode: LooperMode.song), takeLocked: false),
        isFalse,
      );
      expect(
        canResume(state(tracks, mode: LooperMode.free), takeLocked: false),
        isTrue,
      );
    });
  });

  group('isSounding', () {
    test('requires content, unmuted, and a running playhead', () {
      expect(
        isSounding(const Track(state: TrackState.playing, lengthFrames: 100)),
        isTrue,
      );
      expect(
        isSounding(
          const Track(state: TrackState.overdubbing, lengthFrames: 100),
        ),
        isTrue,
      );
      expect(
        isSounding(
          const Track(
            state: TrackState.playing,
            muted: true,
            lengthFrames: 100,
          ),
        ),
        isFalse,
      );
      expect(
        isSounding(const Track(state: TrackState.stopped, lengthFrames: 100)),
        isFalse,
      );
      expect(isSounding(const Track()), isFalse);
    });
  });

  group('armedTracks', () {
    test('while parked, the parked-resume set IS the armed set', () {
      final looper = _stateWith(
        _tracksWith(const [
          Track(state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
        ]),
      );
      const overlay = ControlState(
        mode: InteractionMode.mute,
        parkedResume: {1},
      );
      expect(armedTracks(looper, overlay), {1});
    });

    test('while running, armed = sounding minus excluded — derived fresh', () {
      final looper = _stateWith(
        _tracksWith(const [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          Track(
            channel: 2,
            state: TrackState.playing,
            muted: true,
            lengthFrames: 48000,
          ),
        ]),
      );
      const overlay = ControlState(mode: InteractionMode.mute, excluded: {1});
      expect(armedTracks(looper, overlay), {0});
    });
  });

  group('projectTrackLed', () {
    test('Fade mode: lit while fading or faded, dark at full level', () {
      final looper = _stateWith(
        _tracksWith(const [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(
            channel: 1,
            state: TrackState.playing,
            lengthFrames: 48000,
            fade: FadeImage(amount: 0, target: 0),
          ),
          Track(
            channel: 2,
            state: TrackState.stopped,
            lengthFrames: 48000,
            fade: FadeImage(amount: .5, fullTravelSeconds: 4),
          ),
        ]),
      );
      const overlay = ControlState(mode: InteractionMode.fade);
      expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.off);
      expect(projectTrackLed(looper, overlay, 1), PedalTrackLed.blue);
      // A stopped track still reports its envelope, never audibility.
      expect(projectTrackLed(looper, overlay, 2), PedalTrackLed.blue);
      expect(projectTrackLed(looper, overlay, 3), PedalTrackLed.off);
    });

    test('Fade mode: an emptied track stays dark before its reset lands', () {
      // Clear publishes EMPTY before the callback publishes the unity image.
      final looper = _stateWith(
        _tracksWith(const [Track(fade: FadeImage(amount: 0, target: 0))]),
      );
      const overlay = ControlState(mode: InteractionMode.fade);
      expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.off);
    });

    test('Mute mode: armed and audible reads green, muted reads off', () {
      final looper = _stateWith(
        _tracksWith(const [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(
            channel: 1,
            state: TrackState.playing,
            muted: true,
            lengthFrames: 48000,
          ),
        ]),
      );
      const overlay = ControlState(mode: InteractionMode.mute);
      expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.green);
      expect(projectTrackLed(looper, overlay, 1), PedalTrackLed.off);
      expect(projectTrackLed(looper, overlay, 2), PedalTrackLed.off);
    });

    test('Rec mode: the cursor and any capturing track read red', () {
      final looper = _stateWith(
        _tracksWith(const [Track(channel: 3, state: TrackState.recording)]),
        masterLengthFrames: 0,
      );
      const overlay = ControlState(cursor: 1);
      expect(projectTrackLed(looper, overlay, 1), PedalTrackLed.red);
      expect(projectTrackLed(looper, overlay, 3), PedalTrackLed.red);
      expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.off);
    });

    test(
      'FX mode: blue when the Track chain is engaged, dark when bypassed',
      () {
        final looper = _stateWith(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 48000,
              chainEnabled: false,
            ),
          ]),
        );
        const overlay = ControlState(mode: InteractionMode.fx, cursor: 1);
        expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.blue);
        expect(projectTrackLed(looper, overlay, 1), PedalTrackLed.off);
        // Neither the cursor nor mute/record state leaks into the FX reading:
        // channel 1 is the cursor and still reads dark.
        expect(projectTrackLed(looper, overlay, 2), PedalTrackLed.blue);
      },
    );

    test('FX mode: an EMPTY track with an engaged chain still reads blue', () {
      // The LED reports the flag the stomp toggles, so every stomp gives
      // feedback — a lit LED promises "in circuit", not "has effects".
      final looper = _stateWith(_tracksWith(const []), masterLengthFrames: 0);
      const overlay = ControlState(mode: InteractionMode.fx);
      expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.blue);
    });

    test('FX mode: a channel the engine does not expose reads dark', () {
      final looper = _stateWith(const [Track()], masterLengthFrames: 0);
      const overlay = ControlState(mode: InteractionMode.fx);
      expect(projectTrackLed(looper, overlay, 7), PedalTrackLed.off);
    });

    test('redo after undo-to-empty relights with NO stored set to update', () {
      // The original bug class, retired by derivation: an undone-to-empty
      // track (dark) that redo resurrects reads green off the very next
      // snapshot — nothing stored needs reconciling.
      const overlay = ControlState(mode: InteractionMode.mute);
      final empty = _stateWith(_tracksWith(const [Track(redoDepth: 2)]));
      expect(projectTrackLed(empty, overlay, 0), PedalTrackLed.off);

      final resurrected = _stateWith(
        _tracksWith(const [
          Track(state: TrackState.playing, lengthFrames: 48000, redoDepth: 1),
        ]),
      );
      expect(projectTrackLed(resurrected, overlay, 0), PedalTrackLed.green);
    });
  });

  group('projectFrame', () {
    test('carries the overlay cursor / bank / mode onto the wire', () {
      final looper = _stateWith(_tracksWith(const []), masterLengthFrames: 0);
      const overlay = ControlState(cursor: 5, activeBank: 1, trackBank: 1);
      final frame = projectFrame(looper, overlay);
      expect(frame.selectedTrack, 5);
      expect(frame.activeBank, 1);
      expect(frame.mode, PedalMode.rec);
      expect(frame.clearFadeActive, isFalse);
    });

    test('the mode indicator distinguishes all four modes on the wire', () {
      final looper = _stateWith(_tracksWith(const []), masterLengthFrames: 0);
      // From the frame alone — its MODE field plus the trackLeds meaning it
      // selects — the live mode is identifiable (SC-1).
      const modes = {
        InteractionMode.record: PedalMode.rec,
        InteractionMode.mute: PedalMode.play,
        InteractionMode.fx: PedalMode.fx,
        InteractionMode.custom: PedalMode.custom,
      };
      for (final entry in modes.entries) {
        expect(
          projectFrame(looper, ControlState(mode: entry.key)).mode,
          entry.value,
          reason: '${entry.key.name} must project its own wire mode',
        );
      }
      expect(modes.values.toSet(), hasLength(4)); // no two modes collide
    });

    test('overdub in red (Setup › Appearance) lights the ring and the '
        'Rec/Play pedal red (SEG-229)', () {
      final frame = projectFrame(
        _stateWith(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
          ]),
        ),
        const ControlState(),
        overdubRed: true,
      );
      expect(frame.globalColor, GlobalColor.red);
      final amber = projectFrame(
        _stateWith(
          _tracksWith(const [
            Track(state: TrackState.overdubbing, lengthFrames: 48000),
          ]),
        ),
        const ControlState(),
      );
      expect(
        frame.pedalColors[PedalButton.recPlay.index],
        isNot(amber.pedalColors[PedalButton.recPlay.index]),
      );
    });

    test('global color: recording red, overdub amber, playing green', () {
      const overlay = ControlState();
      expect(
        projectFrame(
          _stateWith(
            _tracksWith(const [Track(state: TrackState.recording)]),
            masterLengthFrames: 0,
          ),
          overlay,
        ).globalColor,
        GlobalColor.red,
      );
      expect(
        projectFrame(
          _stateWith(
            _tracksWith(const [
              Track(state: TrackState.overdubbing, lengthFrames: 48000),
            ]),
          ),
          overlay,
        ).globalColor,
        GlobalColor.amber,
      );
      expect(
        projectFrame(
          _stateWith(
            _tracksWith(const [
              Track(state: TrackState.playing, lengthFrames: 48000),
            ]),
          ),
          overlay,
        ).globalColor,
        GlobalColor.green,
      );
      // Recording while another loop plays: red, the take's own colour.
      expect(
        projectFrame(
          _stateWith(
            _tracksWith(const [
              Track(state: TrackState.recording),
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            ]),
          ),
          overlay,
        ).globalColor,
        GlobalColor.red,
      );
    });

    test('ring length renders only while something holds a loop', () {
      const overlay = ControlState();
      // A loop: one second at 48 kHz reads one million micros.
      final playing = projectFrame(
        _stateWith(
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
          ]),
        ),
        overlay,
      );
      expect(playing.loopLengthMicros, 1000000);

      // Undone-to-empty ghost grid: master survives engine-side, but with no
      // content anywhere the ring must go dark.
      final ghost = projectFrame(
        _stateWith(_tracksWith(const [Track(redoDepth: 1)])),
        overlay,
      );
      expect(ghost.loopLengthMicros, 0);
    });

    test('flags the held Clear footswitch', () {
      final frame = projectFrame(
        _stateWith(_tracksWith(const []), masterLengthFrames: 0),
        const ControlState(),
        clearFadeActive: true,
      );
      expect(frame.clearFadeActive, isTrue);
    });

    test('performanceArmed defaults to false when omitted', () {
      final frame = projectFrame(
        _stateWith(_tracksWith(const []), masterLengthFrames: 0),
        const ControlState(),
      );
      expect(frame.performanceArmed, isFalse);
    });

    test('carries performanceArmed: true onto the wire (D-PEDAL)', () {
      final frame = projectFrame(
        _stateWith(_tracksWith(const []), masterLengthFrames: 0),
        const ControlState(),
        performanceArmed: true,
      );
      expect(frame.performanceArmed, isTrue);
    });

    test('asserts the invariant spec on an inconsistent projection input', () {
      // A stored resume set referencing an empty track violates
      // stored-intent-playable — the projection-time assert catches it.
      expect(
        () => projectFrame(
          _stateWith(_tracksWith(const []), masterLengthFrames: 0),
          const ControlState(parkedResume: {3}),
        ),
        throwsA(isA<Error>()),
      );
    });
  });

  group('clearHoldProgress (#1534)', () {
    const threshold = Duration(milliseconds: 800);

    test('runs from 0 at the press to 255 at the threshold', () {
      expect(clearHoldProgress(Duration.zero, threshold), 0);
      expect(
        clearHoldProgress(const Duration(milliseconds: 200), threshold),
        63,
      );
      expect(
        clearHoldProgress(const Duration(milliseconds: 400), threshold),
        127,
      );
      expect(
        clearHoldProgress(const Duration(milliseconds: 799), threshold),
        254,
      );
      expect(clearHoldProgress(threshold, threshold), 255);
    });

    test('rises with every step of the hold and never runs ahead', () {
      var last = -1;
      for (var ms = 0; ms <= 800; ms += 20) {
        final progress = clearHoldProgress(
          Duration(milliseconds: ms),
          threshold,
        );
        expect(progress, greaterThan(last));
        expect(progress, lessThanOrEqualTo(ms * 255 ~/ 800));
        last = progress;
      }
    });

    test('stays full past the threshold and never goes negative', () {
      expect(clearHoldProgress(const Duration(seconds: 5), threshold), 255);
      expect(
        clearHoldProgress(const Duration(milliseconds: -20), threshold),
        0,
      );
    });

    test('a zero threshold is already full', () {
      expect(clearHoldProgress(Duration.zero, Duration.zero), 255);
    });
  });

  group("a clear-hold fill shows the held pill's own state (#1534)", () {
    final looper = LooperState(
      transport: const TransportState(deviceRunning: true),
      tracks: _tracksWith(const [
        Track(state: TrackState.playing, lengthFrames: 48000),
        Track(channel: 1, state: TrackState.recording),
      ]),
      status: const EngineStatus(sampleRate: 48000),
    );
    // A press selects its track, and Record lights the selected track and
    // any capturing one.
    const record = ControlState();

    test('a held pedal reads pressed without a fill', () {
      final frame = projectFrame(
        looper,
        record,
        pressed: const {PedalButton.track1, PedalButton.track2},
      );
      expect(frame.colorFor(PedalButton.track1), ledWhite);
      expect(frame.colorFor(PedalButton.track2), ledWhite);
    });

    test('under a fill it reads its state: armed and recording red', () {
      final frame = projectFrame(
        looper,
        record,
        pressed: const {PedalButton.track1, PedalButton.track2},
        clearFilling: const {PedalButton.track1, PedalButton.track2},
      );
      expect(frame.isOn(PedalButton.track1), isTrue);
      expect(frame.colorFor(PedalButton.track1), ledRed);
      expect(frame.colorFor(PedalButton.track2), ledRed);
    });

    test('under a fill a dark state stays lit, as pressed', () {
      final frame = projectFrame(
        looper,
        record,
        pressed: const {PedalButton.track4},
        clearFilling: const {PedalButton.track4},
      );
      expect(frame.isOn(PedalButton.track4), isTrue);
      expect(frame.colorFor(PedalButton.track4), ledWhite);
    });

    test('a fill without a held contact changes nothing', () {
      expect(
        projectFrame(looper, record, clearFilling: const {PedalButton.track1}),
        projectFrame(looper, record),
      );
    });
  });

  group('a track waiting to start (SEG-201)', () {
    LooperState rig({double progress = 0.5}) => _stateWith(
      _tracksWith([
        const Track(state: TrackState.playing, lengthFrames: 48000),
        Track(
          channel: 1,
          state: TrackState.stopped,
          lengthFrames: 48000,
          wait: TrackWait.start,
          waitProgress: progress,
        ),
      ]),
    );

    test('reads green with its pill filling, in Record and in Mute', () {
      for (final mode in [InteractionMode.record, InteractionMode.mute]) {
        final frame = projectFrame(rig(), ControlState(mode: mode, cursor: 1));
        expect(frame.trackLeds[1], PedalTrackLed.green, reason: mode.name);
        expect(frame.queuedButton, PedalButton.track2, reason: mode.name);
        expect(frame.queuedProgress, 127, reason: mode.name);
      }
    });

    test('does not count as parked, and shows no fill in other modes', () {
      final waiting = _stateWith(
        _tracksWith(const [
          Track(
            state: TrackState.stopped,
            lengthFrames: 48000,
            wait: TrackWait.start,
          ),
        ]),
      );
      expect(isParked(waiting), isFalse);
      final frame = projectFrame(
        waiting,
        const ControlState(mode: InteractionMode.fade),
      );
      expect(frame.queuedButton, isNull);
    });
  });

  group('Song queue (#1077, #1323)', () {
    LooperState song({
      int queued = 1,
      double progress = 0.5,
      bool record = false,
      LooperMode mode = LooperMode.song,
      List<Track>? tracks,
    }) => LooperState(
      transport: TransportState(
        deviceRunning: true,
        looperMode: mode,
        songQueuedTrack: queued,
        songQueueProgress: progress,
        songQueueRecord: record,
      ),
      tracks:
          tracks ??
          _tracksWith(const [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 96000),
            Track(channel: 5, state: TrackState.stopped, lengthFrames: 96000),
          ]),
      status: const EngineStatus(sampleRate: 48000),
    );
    const record = ControlState(cursor: 5);
    const mute = ControlState(mode: InteractionMode.mute);

    test('a section waiting to play reads green and its pill fills', () {
      // The cursor sits elsewhere; the waiting section still reads green.
      final frame = projectFrame(song(), record);
      expect(frame.trackLeds[1], PedalTrackLed.green);
      expect(frame.trackLeds[5], PedalTrackLed.red);
      expect(frame.queuedButton, PedalButton.track2);
      expect(frame.queuedProgress, 127);
      expect(frame.isOn(PedalButton.track2), isTrue);
      expect(frame.colorFor(PedalButton.track2), ledGreen);
      // On the cursor itself the wait wins until the section starts.
      final onCursor = projectFrame(song(), const ControlState(cursor: 1));
      expect(onCursor.trackLeds[1], PedalTrackLed.green);
      expect(onCursor.queuedButton, PedalButton.track2);
    });

    test('a section waiting to record reads red and its pill fills', () {
      final waiting = song(
        queued: 2,
        record: true,
        tracks: _tracksWith(const [
          Track(state: TrackState.playing, lengthFrames: 48000),
        ]),
      );
      final frame = projectFrame(waiting, record);
      expect(frame.trackLeds[2], PedalTrackLed.red);
      expect(frame.queuedButton, PedalButton.track3);
      expect(frame.queuedProgress, 127);
      expect(frame.colorFor(PedalButton.track3), ledRed);
      final overdub = projectFrame(song(record: true), record);
      expect(overdub.trackLeds[1], PedalTrackLed.red);
      expect(overdub.colorFor(PedalButton.track2), ledRed);
    });

    test('a waiting Band section fills too, in Mute mode as well', () {
      final frame = projectFrame(song(mode: LooperMode.band), record);
      expect(frame.queuedButton, PedalButton.track2);
      expect(frame.trackLeds[1], PedalTrackLed.green);
      // A Mute-mode press on a stopped Band section joins it, which waits.
      final muted = projectFrame(song(mode: LooperMode.band), mute);
      expect(muted.queuedButton, PedalButton.track2);
      expect(muted.trackLeds[1], PedalTrackLed.green);
      // In the Record map's colours, as in Record mode.
      expect(muted.colorFor(PedalButton.track2), ledGreen);
      final mutedRecord = projectFrame(
        song(mode: LooperMode.band, record: true),
        mute,
      );
      expect(mutedRecord.colorFor(PedalButton.track2), ledRed);
    });

    test('the fill never reaches a full pill', () {
      expect(projectFrame(song(progress: 0), record).queuedProgress, 0);
      expect(
        projectFrame(song(progress: 0.999999), record).queuedProgress,
        254,
      );
      expect(projectFrame(song(progress: 1), record).queuedProgress, 254);
    });

    test('a section on the other bank has no pill on the plate', () {
      final a = projectFrame(song(queued: 5), const ControlState());
      expect(a.trackLeds[5], PedalTrackLed.green);
      expect(a.queuedButton, isNull);
      expect(a.queuedProgress, 0);
      final b = projectFrame(
        song(queued: 5),
        const ControlState(activeBank: 1, trackBank: 1),
      );
      expect(b.queuedButton, PedalButton.track2);
    });

    test("nothing waits outside Song and Band, in Song's Mute mode, in other "
        'modes or on an empty section waiting to play', () {
      for (final (looper, overlay) in [
        (song(mode: LooperMode.multi), record),
        (song(), mute),
        (song(), const ControlState(mode: InteractionMode.fx)),
        (song(queued: 3), record),
        (song(queued: -1), record),
      ]) {
        final frame = projectFrame(looper, overlay);
        expect(frame.queuedButton, isNull);
        expect(frame.queuedProgress, 0);
      }
    });

    test("Song's Mute mode shows each unmuted section with a take", () {
      final rig = song(
        queued: -1,
        progress: 0,
        tracks: _tracksWith(const [
          Track(state: TrackState.stopped, lengthFrames: 48000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
          Track(
            channel: 2,
            state: TrackState.stopped,
            lengthFrames: 96000,
            muted: true,
          ),
        ]),
      );
      final frame = projectFrame(
        rig,
        const ControlState(mode: InteractionMode.mute),
      );
      expect(frame.trackLeds[0], PedalTrackLed.green);
      expect(frame.trackLeds[1], PedalTrackLed.green);
      expect(frame.trackLeds[2], PedalTrackLed.off); // muted
      expect(frame.trackLeds[3], PedalTrackLed.off); // empty
    });
  });
}
