import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/model/interaction_mode.dart';

import '../helpers/pedal_lights.dart';

LooperState _looper(List<Track> overrides, {int masterLengthFrames = 48000}) =>
    LooperState(
      transport: TransportState(
        deviceRunning: true,
        masterLengthFrames: masterLengthFrames,
      ),
      tracks: [
        for (var i = 0; i < 8; i++)
          overrides.firstWhere(
            (t) => t.channel == i,
            orElse: () => Track(channel: i),
          ),
      ],
      status: const EngineStatus(sampleRate: 48000),
    );

final LooperState _empty = _looper(const [], masterLengthFrames: 0);

/// The light of every pedal, by button, for a projection with no frame
/// invariants in the way.
Map<PedalButton, PedalLedState?> _lights(
  LooperState looper,
  ControlState overlay, {
  Map<PedalButton, bool> physicalCustomStates = const {},
  Map<PedalButton, bool> tunerStates = const {},
  Map<PedalButton, bool> sessionStates = const {},
  Set<PedalButton> pressed = const {},
}) {
  final frame = projectFrame(looper, overlay);
  final lights = projectPedalLights(
    looper,
    overlay,
    frame.trackLeds,
    global: frame.globalColor,
    physicalCustomStates: physicalCustomStates,
    tunerStates: tunerStates,
    sessionStates: sessionStates,
    pressed: pressed,
  );
  return {for (final b in PedalButton.values) b: lights[b.index]};
}

const _magenta = PedalColor(200, 0, 200);

void main() {
  group('defaults are the pedal original colours', () {
    test('MODE lights in the mode colour (FootRules), whatever the '
        'lights', () {
      var leds = const PedalLedMap();
      for (final light in PedalLight.values) {
        leds = leds.withColour(light, _magenta);
      }
      for (final mode in InteractionMode.values) {
        expect(
          projectFrame(
            _empty,
            ControlState(
              mode: mode,
              pedalSetup: PedalSetup(leds: leds),
            ),
          ).colorFor(PedalButton.mode),
          switch (mode) {
            InteractionMode.record => ledRed,
            InteractionMode.mute => ledGreen,
            InteractionMode.mixer => ledMixerMode,
            InteractionMode.fx => ledFxMode,
            InteractionMode.custom => ledCustomMode,
            _ => ledToolMode,
          },
          reason: mode.name,
        );
      }
    });
  });

  group('Record mode', () {
    const overlay = ControlState(cursor: 1);
    final looper = _looper(const [
      Track(state: TrackState.recording),
      Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
      Track(channel: 2, state: TrackState.overdubbing, lengthFrames: 48000),
      Track(channel: 3, state: TrackState.playing, lengthFrames: 48000),
    ]);

    test('the armed track keeps its light whatever it is doing, and others '
        'light while they capture', () {
      final lights = _lights(looper, overlay.copyWith(cursor: 3));
      expect(lights[PedalButton.track1], PedalLedState.recording);
      expect(lights[PedalButton.track2], isNull);
      expect(lights[PedalButton.track3], PedalLedState.overdubbing);
      expect(lights[PedalButton.track4], PedalLedState.selected);
      final frame = projectFrame(looper, overlay.copyWith(cursor: 2));
      expect(frame.colorFor(PedalButton.track3), ledRed);
      expect(
        _lights(looper, overlay)[PedalButton.track2],
        PedalLedState.selected,
      );
    });

    test('each light is one colour on every pedal that shows it', () {
      final frame = projectFrame(looper, overlay);
      expect(frame.colorFor(PedalButton.track1), ledRed);
      expect(frame.colorFor(PedalButton.track2), ledRed);
      expect(frame.colorFor(PedalButton.track3), ledAmber);
      expect(frame.colorFor(PedalButton.recPlay), ledRed);
      expect(frame.colorFor(PedalButton.mode), ledRed);

      final edited = projectFrame(
        looper,
        overlay.copyWith(
          pedalSetup: PedalSetup(
            leds: const PedalLedMap()
                .withColour(PedalLight.recording, _magenta)
                .withColour(PedalLight.selected, ledGreen),
          ),
        ),
      );
      expect(edited.colorFor(PedalButton.track1), _magenta);
      expect(edited.colorFor(PedalButton.recPlay), _magenta);
      expect(edited.colorFor(PedalButton.track2), ledGreen);
      expect(edited.colorFor(PedalButton.track3), ledAmber);
      expect(edited.colorFor(PedalButton.mode), ledRed);
    });

    test('Rec/Play: recording, playing, dark with nothing recorded', () {
      expect(
        _lights(looper, overlay)[PedalButton.recPlay],
        PedalLedState.recording,
      );
      final playing = _looper(const [
        Track(state: TrackState.playing, lengthFrames: 48000),
      ]);
      expect(
        _lights(playing, overlay)[PedalButton.recPlay],
        PedalLedState.playing,
      );
      expect(
        projectFrame(playing, overlay).colorFor(PedalButton.recPlay),
        ledGreen,
      );
      expect(_lights(_empty, overlay)[PedalButton.recPlay], isNull);
      // A performance recording is not the loop: it lights nothing here.
      expect(
        projectFrame(
          _empty,
          overlay,
          performanceArmed: true,
        ).isOn(PedalButton.recPlay),
        isFalse,
      );
    });

    test('Rec/Play stays green while the loop is stopped or muted', () {
      const stopped = Track(state: TrackState.stopped, lengthFrames: 48000);
      const muted = Track(
        state: TrackState.playing,
        lengthFrames: 48000,
        muted: true,
      );
      for (final mode in [
        InteractionMode.record,
        InteractionMode.mute,
        InteractionMode.fx,
      ]) {
        for (final track in [stopped, muted]) {
          for (final armed in [false, true]) {
            final frame = projectFrame(
              _looper([track]),
              ControlState(mode: mode),
              performanceArmed: armed,
            );
            expect(
              frame.colorFor(PedalButton.recPlay),
              ledGreen,
              reason: '${mode.name} ${track.state.name} $armed',
            );
          }
        }
      }
    });

    test('Stop, Undo and Clear light only while held', () {
      final lights = _lights(_empty, const ControlState());
      for (final b in [PedalButton.stop, PedalButton.undo, PedalButton.clear]) {
        expect(lights[b], isNull, reason: b.name);
      }
    });

    test('Bank lights for bank B', () {
      expect(_lights(_empty, const ControlState())[PedalButton.bank], isNull);
      expect(
        _lights(
          _empty,
          const ControlState(activeBank: 1, trackBank: 1),
        )[PedalButton.bank],
        PedalLedState.laterBank,
      );
    });
  });

  group('the press flash', () {
    final looper = _looper(const [
      Track(state: TrackState.playing, lengthFrames: 48000),
    ]);
    final allWhite = ControlState(
      mode: InteractionMode.mute,
      pedalSetup: PedalSetup(
        colours: const PedalColours().withSet(PedalColourSet.allWhite),
      ),
    );

    test('a pedal lit white stays white: a press never darkens it', () {
      final frame = projectFrame(
        looper,
        allWhite,
        pressed: const {PedalButton.track1},
      );
      expect(frame.isOn(PedalButton.track1), isTrue);
      expect(frame.colorFor(PedalButton.track1), ledWhite);
    });

    test('a pedal lit in another colour flashes white', () {
      const held = {PedalButton.track1};
      final frame = projectFrame(
        looper,
        const ControlState(mode: InteractionMode.mute),
        pressed: held,
      );
      expect(frame.colorFor(PedalButton.track1), ledWhite);
    });

    test('a dark pedal flashes white, under All white too', () {
      const held = {PedalButton.track2};
      final frame = projectFrame(looper, allWhite, pressed: held);
      expect(frame.isOn(PedalButton.track2), isTrue);
      expect(frame.colorFor(PedalButton.track2), ledWhite);
    });

    test('MODE, red in Tracks, flashes white when pressed', () {
      const tracks = ControlState();
      expect(projectFrame(looper, tracks).colorFor(PedalButton.mode), ledRed);
      expect(
        projectFrame(
          looper,
          tracks,
          pressed: const {PedalButton.mode},
        ).colorFor(PedalButton.mode),
        ledWhite,
      );
    });
  });

  test('Mute mode: a playing or armed track is green, a muted one dark', () {
    final looper = _looper(const [
      Track(state: TrackState.playing, lengthFrames: 48000),
    ]);
    const overlay = ControlState(mode: InteractionMode.mute);
    expect(_lights(looper, overlay)[PedalButton.track1], PedalLedState.playing);
    expect(_lights(looper, overlay)[PedalButton.track2], isNull);
    final frame = projectFrame(looper, overlay);
    expect(frame.colorFor(PedalButton.track1), ledGreen);
    expect(frame.colorFor(PedalButton.mode), ledGreen);
    final stopped = projectFrame(
      _looper(const [
        Track(state: TrackState.stopped, lengthFrames: 48000),
        Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
      ]),
      overlay.copyWith(parkedResume: const {0}),
    );
    expect(stopped.colorFor(PedalButton.track1), ledGreen);
    expect(stopped.isOn(PedalButton.track2), isFalse);
    // The pedal colours do not change it; a dark pedal is still dark.
    final white = projectFrame(
      looper,
      overlay.copyWith(
        pedalSetup: PedalSetup(
          colours: const PedalColours().withSet(PedalColourSet.allWhite),
        ),
      ),
    );
    expect(white.colorFor(PedalButton.track1), ledGreen);
    expect(white.isOn(PedalButton.track2), isFalse);
  });

  group('FX mode', () {
    const overlay = ControlState(mode: InteractionMode.fx);

    test('an engaged chain is lit in its pedal colour', () {
      final looper = _looper([
        Track(
          state: TrackState.playing,
          lengthFrames: 48000,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        ),
      ]);
      expect(
        _lights(looper, overlay)[PedalButton.track1],
        PedalLedState.engaged,
      );
      // An empty chain is on by its switch, and has nothing to be on.
      expect(_lights(looper, overlay)[PedalButton.track2], isNull);
      expect(
        projectFrame(looper, overlay).colorFor(PedalButton.track1),
        const PedalColours().of(PedalButton.track1),
      );
      expect(
        projectFrame(looper, overlay).colorFor(PedalButton.mode),
        ledFxMode,
      );
    });

    test('a chain held off for room is dark, whatever its own switch', () {
      const looper = LooperState(tracks: [Track(), Track(channel: 1)]);
      const address = FxAddress(stage: FxStage.track);
      expect(projectTrackLed(looper, overlay, 0), PedalTrackLed.blue);
      final held = LooperState(tracks: looper.tracks, fxHeld: {address});
      expect(projectTrackLed(held, overlay, 0), PedalTrackLed.off);
      expect(projectTrackLed(held, overlay, 1), PedalTrackLed.blue);
      expect(sameTrackChains(looper, held), isFalse);
    });

    test('a bound Clear lights for what it drives; Rec/Play, Stop and Undo '
        'keep their jobs and their Record mode lights', () {
      const on = (lit: true, stale: false, press: null, hold: null);
      final lights = _lights(
        _empty,
        ControlState(
          mode: InteractionMode.fx,
          globalBindings: PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.clear),
              target: const FxChainTarget(FxAddress(stage: FxStage.output))
                  .canonicalString(),
            ),
          ]),
          fxSwitches: const {PedalButton.clear: on},
        ),
      );
      expect(lights[PedalButton.clear], PedalLedState.engaged);
      expect(lights[PedalButton.recPlay], isNull);
      expect(lights[PedalButton.stop], isNull);
      expect(lights[PedalButton.undo], isNull);
    });

    test('Rec/Play shows the loop state: a recording track lights it '
        'recording, a playing one playing', () {
      final recording = _looper(const [Track(state: TrackState.recording)]);
      expect(
        _lights(recording, overlay)[PedalButton.recPlay],
        PedalLedState.recording,
      );
      expect(
        projectFrame(recording, overlay).colorFor(PedalButton.recPlay),
        ledRed,
      );
      final playing = _looper(const [
        Track(state: TrackState.playing, lengthFrames: 48000),
      ]);
      expect(
        _lights(playing, overlay)[PedalButton.recPlay],
        PedalLedState.playing,
      );
    });
  });

  test('Fade, Reverse and Peel light their track state blue', () {
    for (final (mode, track, state) in [
      (
        InteractionMode.fade,
        const Track(
          state: TrackState.playing,
          lengthFrames: 48000,
          fade: FadeImage(amount: 0, target: 0),
        ),
        PedalLedState.fading,
      ),
      (
        InteractionMode.reverse,
        const Track(
          state: TrackState.playing,
          lengthFrames: 48000,
          reversed: true,
        ),
        PedalLedState.reversed,
      ),
      (
        InteractionMode.peel,
        const Track(
          state: TrackState.playing,
          lengthFrames: 48000,
          peelDepth: 2,
        ),
        PedalLedState.peelable,
      ),
    ]) {
      final looper = _looper([track]);
      final overlay = ControlState(mode: mode);
      final lights = _lights(looper, overlay);
      expect(lights[PedalButton.track1], state, reason: mode.name);
      // Slot-less pedals stay dark on these surfaces until pressed.
      expect(lights[PedalButton.recPlay], isNull, reason: mode.name);
      expect(lights[PedalButton.stop], isNull, reason: mode.name);
      final frame = projectFrame(looper, overlay);
      // Lit in Track pedal 1's own colour: the state is lit, not a hue.
      expect(
        frame.colorFor(PedalButton.track1),
        const PedalColours().of(PedalButton.track1),
        reason: mode.name,
      );
      expect(frame.colorFor(PedalButton.mode), ledToolMode, reason: mode.name);
    }
  });

  test('Multiply and Divide light the selected recorded track in its '
      'pedal colour', () {
    final looper = _looper(const [
      Track(state: TrackState.playing, lengthFrames: 48000),
    ]);
    for (final mode in [InteractionMode.multiply, InteractionMode.divide]) {
      final overlay = ControlState(mode: mode);
      expect(
        _lights(looper, overlay)[PedalButton.track1],
        PedalLedState.selected,
        reason: mode.name,
      );
      expect(
        projectFrame(looper, overlay).colorFor(PedalButton.track1),
        const PedalColours().of(PedalButton.track1),
        reason: mode.name,
      );
    }
  });

  test('Mixer lights the selected channel, and Bank for its next page', () {
    const overlay = ControlState(
      mode: InteractionMode.mixer,
      activeBank: 1,
      footMixer: FootMixerSelection(channel: 2),
    );
    final lights = _lights(_empty, overlay);
    expect(lights[PedalButton.track3], PedalLedState.selected);
    expect(lights[PedalButton.track1], isNull);
    expect(lights[PedalButton.bank], PedalLedState.lit);
    expect(
      _lights(_empty, overlay, pressed: {PedalButton.bank})[PedalButton.bank],
      PedalLedState.pressed,
    );
  });

  test("Mixer lights an instrument's pedal on the page it sits on (#1197)", () {
    const keys = LiveSource.instrument(
      slot: 0,
      instrument: 'keys',
      name: 'Electric keys',
    );
    // Four jacks fill page 1; the instrument is the first channel of page 2.
    const looper = LooperState(
      status: EngineStatus(
        inputChannels: 4,
        isConnected: true,
        devicePresent: true,
      ),
      liveSources: [keys],
    );
    final overlay = ControlState(
      mode: InteractionMode.mixer,
      footMixer: FootMixerSelection(
        domain: FootMixerDomain.inputs,
        page: 1,
        channel: keys.source,
      ),
    );
    final lights = _lights(looper, overlay);
    expect(lights[PedalButton.track1], PedalLedState.selected);
    expect(lights[PedalButton.track2], isNull);
  });

  test('Tuner lights the tuned input, Stop while muted, a later page, and the '
      'reference pedals', () {
    const overlay = ControlState(mode: InteractionMode.tuner);
    final lights = _lights(
      _empty,
      overlay,
      tunerStates: const {
        PedalButton.track2: true,
        PedalButton.stop: true,
        PedalButton.bank: true,
        PedalButton.track1: false,
      },
    );
    expect(lights[PedalButton.track2], PedalLedState.tuned);
    expect(lights[PedalButton.stop], PedalLedState.muted);
    expect(lights[PedalButton.bank], PedalLedState.laterBank);
    expect(lights[PedalButton.track1], isNull);
    expect(lights[PedalButton.undo], PedalLedState.lit);
    expect(lights[PedalButton.clear], PedalLedState.lit);
  });

  test('Sessions lights the open session and a later page, and nothing else '
      'unless held (#1910)', () {
    const overlay = ControlState(mode: InteractionMode.sessions);
    final playing = _looper(const [
      Track(state: TrackState.playing, lengthFrames: 48000),
    ]);
    final lights = _lights(
      playing,
      overlay,
      sessionStates: const {
        PedalButton.track3: true,
        PedalButton.bank: true,
        PedalButton.track1: false,
      },
      pressed: const {PedalButton.undo},
    );
    expect(lights[PedalButton.track3], PedalLedState.selected);
    expect(lights[PedalButton.bank], PedalLedState.laterBank);
    expect(lights[PedalButton.mode], PedalLedState.current);
    expect(lights[PedalButton.track1], isNull);
    // A playing loop does not light the track switches or Rec / Play here.
    expect(lights[PedalButton.track2], isNull);
    expect(lights[PedalButton.recPlay], isNull);
    expect(lights[PedalButton.clear], isNull);
    expect(lights[PedalButton.undo], PedalLedState.pressed);
  });

  group('the hold to open on the Sessions face (#1921)', () {
    const overlay = ControlState(mode: InteractionMode.sessions);
    const held = PedalButton.track3;

    test('fills the held switch left to right in its own colour, as an '
        "open session's switch is lit", () {
      final frame = projectFrame(
        _empty,
        overlay,
        sessionStates: const {PedalButton.track1: true},
        sessionHeld: const {held},
        openFill: (button: held, progress: 100),
        pressed: const {held},
      );
      expect(frame.queuedButton, held);
      expect(frame.queuedProgress, 100);
      // The board fills a switch only while the frame lights it.
      expect(frame.isOn(held), isTrue);
      // Lit as an open session's switch is: in its own pedal colour.
      expect(frame.pedalColors[held.index], const PedalColours().of(held));
    });

    test('with no fill, a held switch over a session is lit whole in the '
        'same colour: the hold has fired, or cannot open anything', () {
      final frame = projectFrame(
        _empty,
        overlay,
        sessionStates: const {PedalButton.track1: true},
        sessionHeld: const {held},
        pressed: const {held},
      );
      expect(frame.queuedButton, isNull);
      expect(frame.queuedProgress, 0);
      expect(frame.isOn(held), isTrue);
      // Lit as an open session's switch is: in its own pedal colour.
      expect(frame.pedalColors[held.index], const PedalColours().of(held));
    });

    test('belongs to the Sessions face alone', () {
      final frame = projectFrame(
        _empty,
        const ControlState(),
        sessionHeld: const {held},
        openFill: (button: held, progress: 100),
        pressed: const {held},
      );
      expect(frame.queuedButton, isNull);
    });

    test('a waiting Song section is not drawn on the face, so the one fill '
        'the frame has is free for the hold', () {
      expect(showsSectionQueue(_empty, InteractionMode.sessions), isFalse);
    });

    test('a fill on a switch that is not held breaks the invariant', () {
      expect(
        () => projectFrame(
          _empty,
          overlay,
          sessionHeld: const {held},
          openFill: (button: held, progress: 100),
        ),
        throwsStateError,
      );
    });
  });

  group('Custom mode', () {
    final setup = const PedalSetup().withCustom(
      PedalButton.stop,
      bank: 0,
      pair: const ControlGesturePair(
        press: CommandAction(ControlCommand.recordPerformance),
      ),
    );

    test('each pedal lights in its own colour, and in the pressed light '
        'while held', () {
      final overlay = ControlState(
        mode: InteractionMode.custom,
        activeBank: 1,
        customBank: 1,
        pedalSetup: setup.copyWith(
          leds: const PedalLedMap().withColour(PedalLight.pressed, _magenta),
        ),
      );
      final frame = projectFrame(
        _empty,
        overlay,
        physicalCustomStates: const {PedalButton.stop: true},
        pressed: const {PedalButton.undo},
      );
      for (final button in [PedalButton.stop, PedalButton.bank]) {
        expect(frame.isOn(button), isTrue);
        expect(
          frame.colorFor(button),
          const PedalColours().of(button),
          reason: button.name,
        );
      }
      expect(frame.colorFor(PedalButton.mode), ledCustomMode);
      // An unassigned pedal still lights while held.
      expect(frame.isOn(PedalButton.undo), isTrue);
      expect(frame.colorFor(PedalButton.undo), _magenta);
      expect(frame.isOn(PedalButton.recPlay), isFalse);
    });
  });

  test('every press lights its pedal at once in every mode, MODE included, '
      'in the pressed light', () {
    for (final mode in InteractionMode.values) {
      final overlay = ControlState(mode: mode);
      final lights = _lights(
        _empty,
        overlay,
        pressed: PedalButton.values.toSet(),
      );
      for (final button in PedalButton.values) {
        expect(
          lights[button],
          PedalLedState.pressed,
          reason: '${mode.name} ${button.name}',
        );
      }
      final leds = const PedalLedMap().withColour(PedalLight.pressed, _magenta);
      final edited = overlay.copyWith(pedalSetup: PedalSetup(leds: leds));
      final frame = projectFrame(
        _empty,
        edited,
        pressed: PedalButton.values.toSet(),
      );
      for (final button in PedalButton.values) {
        expect(frame.isOn(button), isTrue, reason: '$mode $button');
        expect(frame.colorFor(button), _magenta, reason: '$mode $button');
      }
    }
  });
}
