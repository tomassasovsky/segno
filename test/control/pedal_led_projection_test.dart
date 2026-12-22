import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/model/interaction_mode.dart';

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
  bool performanceArmed = false,
  Map<PedalButton, bool> physicalCustomStates = const {},
  Map<PedalButton, bool> tunerStates = const {},
  Map<PedalButton, bool> sessionStates = const {},
  Map<PedalButton, FxSwitchReading> boundSwitches = const {},
  Set<PedalButton> pressed = const {},
}) {
  final frame = projectFrame(looper, overlay);
  final lights = projectPedalLights(
    looper,
    overlay,
    frame.trackLeds,
    global: frame.globalColor,
    performanceArmed: performanceArmed,
    physicalCustomStates: physicalCustomStates,
    tunerStates: tunerStates,
    sessionStates: sessionStates,
    boundSwitches: boundSwitches,
    pressed: pressed,
  );
  return {for (final b in PedalButton.values) b: lights[b.index]};
}

const _magenta = PedalColor(200, 0, 200);

void main() {
  group('defaults are the pedal original colours', () {
    test('MODE lights in the mode colour (FootRules)', () {
      for (final mode in InteractionMode.values) {
        expect(
          PedalLedMap.schema(mode)[PedalLedGroup.mode]![PedalLedState.current],
          switch (mode) {
            InteractionMode.record => ledWhite,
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

    test('every mode lights from its own map', () {
      for (final mode in InteractionMode.values) {
        final leds = const PedalLedMap().withColor(
          mode,
          PedalLedGroup.mode,
          PedalLedState.current,
          _magenta,
        );
        for (final shown in InteractionMode.values) {
          final frame = projectFrame(
            _empty,
            ControlState(
              mode: shown,
              pedalSetup: PedalSetup(leds: leds),
            ),
          );
          expect(
            frame.colorFor(PedalButton.mode),
            shown == mode
                ? _magenta
                : PedalLedMap.schema(
                    shown,
                  )[PedalLedGroup.mode]![PedalLedState.current],
            reason: '${mode.name} edited, console in ${shown.name}',
          );
        }
      }
    });

    test('a press flashes white, Clear red as it always lit while held', () {
      for (final mode in InteractionMode.values) {
        for (final MapEntry(key: group, value: states) in PedalLedMap.schema(
          mode,
        ).entries) {
          expect(
            states[PedalLedState.pressed],
            group == PedalLedGroup.clear ? ledRed : ledWhite,
            reason: '${mode.name} ${group.name}',
          );
        }
      }
    });

    test('Custom mode owns MODE and Bank only; its pedals default white', () {
      expect(PedalLedMap.schema(InteractionMode.custom).keys, [
        PedalLedGroup.mode,
        PedalLedGroup.bank,
      ]);
      const key = PedalBindingKey(button: PedalButton.stop);
      for (final state in PedalLedMap.customStates) {
        expect(const PedalLedMap().customColorFor(key, state), ledWhite);
      }
    });

    test('every non-Custom mode colours all seven groups', () {
      for (final mode in InteractionMode.values) {
        if (mode == InteractionMode.custom) continue;
        expect(
          PedalLedMap.schema(mode).keys,
          PedalLedGroup.values,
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

    test('track pedals show their own track state', () {
      final lights = _lights(looper, overlay.copyWith(cursor: 3));
      expect(lights[PedalButton.track1], PedalLedState.recording);
      expect(lights[PedalButton.track2], isNull);
      expect(lights[PedalButton.track3], PedalLedState.overdubbing);
      expect(lights[PedalButton.track4], PedalLedState.playing);
      expect(
        _lights(looper, overlay)[PedalButton.track2],
        PedalLedState.selected,
      );
    });

    test('colours default to the original and follow each override', () {
      final frame = projectFrame(looper, overlay);
      expect(frame.colorFor(PedalButton.track1), ledRed);
      expect(frame.colorFor(PedalButton.track2), ledWhite);
      expect(frame.colorFor(PedalButton.track3), ledAmber);
      expect(frame.colorFor(PedalButton.recPlay), ledRed);
      expect(frame.colorFor(PedalButton.mode), ledWhite);
      expect(frame.colorFor(PedalButton.clear), ledRed);

      var leds = const PedalLedMap();
      for (final state in [
        PedalLedState.recording,
        PedalLedState.overdubbing,
        PedalLedState.selected,
      ]) {
        leds = leds.withColor(
          InteractionMode.record,
          PedalLedGroup.tracks,
          state,
          _magenta,
        );
      }
      final edited = projectFrame(
        looper,
        overlay.copyWith(pedalSetup: PedalSetup(leds: leds)),
      );
      for (final b in [
        PedalButton.track1,
        PedalButton.track2,
        PedalButton.track3,
      ]) {
        expect(edited.colorFor(b), _magenta, reason: b.name);
      }
      // Another mode's override never leaks into Record.
      final mute = projectFrame(
        looper,
        overlay.copyWith(
          pedalSetup: PedalSetup(
            leds: const PedalLedMap().withColor(
              InteractionMode.mute,
              PedalLedGroup.mode,
              PedalLedState.current,
              _magenta,
            ),
          ),
        ),
      );
      expect(mute.colorFor(PedalButton.mode), ledWhite);
    });

    test('Rec/Play: recording, playing, idle while armed, dark idle', () {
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
      expect(
        _lights(_empty, overlay, performanceArmed: true)[PedalButton.recPlay],
        PedalLedState.idle,
      );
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

    test('a pedal lit white blinks dark, then shows its white while '
        'held', () {
      const held = {PedalButton.track1};
      final blink = projectFrame(
        looper,
        allWhite,
        pressed: held,
        pressBlink: held,
      );
      // Still lit, in no colour: the board shows it off.
      expect(blink.isLit(PedalButton.track1), isTrue);
      expect(blink.colorFor(PedalButton.track1), ledDark);
      final after = projectFrame(looper, allWhite, pressed: held);
      expect(after.colorFor(PedalButton.track1), PedalColours.white);
    });

    test('a pedal lit in another colour flashes white', () {
      const held = {PedalButton.track1};
      final frame = projectFrame(
        looper,
        const ControlState(mode: InteractionMode.mute),
        pressed: held,
        pressBlink: held,
      );
      expect(frame.colorFor(PedalButton.track1), ledWhite);
    });

    test('a dark pedal flashes white, under All white too', () {
      const held = {PedalButton.track2};
      final frame = projectFrame(
        looper,
        allWhite,
        pressed: held,
        pressBlink: held,
      );
      expect(frame.isLit(PedalButton.track2), isTrue);
      expect(frame.colorFor(PedalButton.track2), ledWhite);
    });

    test('MODE, white in Tracks, blinks dark when pressed', () {
      const held = {PedalButton.mode};
      const tracks = ControlState();
      expect(projectFrame(looper, tracks).colorFor(PedalButton.mode), ledWhite);
      expect(
        projectFrame(
          looper,
          tracks,
          pressed: held,
          pressBlink: held,
        ).colorFor(PedalButton.mode),
        ledDark,
      );
      expect(
        projectFrame(looper, tracks, pressed: held).colorFor(PedalButton.mode),
        ledWhite,
      );
    });
  });

  test('Mute mode: an armed audible track is lit in its pedal colour', () {
    final looper = _looper(const [
      Track(state: TrackState.playing, lengthFrames: 48000),
    ]);
    const overlay = ControlState(mode: InteractionMode.mute);
    expect(_lights(looper, overlay)[PedalButton.track1], PedalLedState.armed);
    expect(_lights(looper, overlay)[PedalButton.track2], isNull);
    final frame = projectFrame(looper, overlay);
    expect(
      frame.colorFor(PedalButton.track1),
      const PedalColours().of(PedalButton.track1),
    );
    expect(frame.colorFor(PedalButton.mode), ledGreen);
    // All white lights it white; a dark pedal is still dark.
    final white = projectFrame(
      looper,
      overlay.copyWith(
        pedalSetup: PedalSetup(
          colours: const PedalColours().withSet(PedalColourSet.allWhite),
        ),
      ),
    );
    expect(white.colorFor(PedalButton.track1), PedalColours.white);
    expect(white.isLit(PedalButton.track2), isFalse);
  });

  group('FX mode', () {
    const overlay = ControlState(mode: InteractionMode.fx);

    test('an engaged chain is lit in its pedal colour', () {
      final looper = _looper(const [
        Track(state: TrackState.playing, lengthFrames: 48000),
      ]);
      expect(
        _lights(looper, overlay)[PedalButton.track1],
        PedalLedState.engaged,
      );
      expect(
        projectFrame(looper, overlay).colorFor(PedalButton.track1),
        const PedalColours().of(PedalButton.track1),
      );
      expect(
        projectFrame(looper, overlay).colorFor(PedalButton.mode),
        ledFxMode,
      );
    });

    test('a bound Clear lights for what it drives; Rec/Play, Stop and Undo '
        'keep their jobs and their Record mode lights', () {
      const on = (lit: true, stale: false);
      final lights = _lights(
        _empty,
        overlay,
        boundSwitches: const {PedalButton.clear: on},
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

  test('Mixer lights the selected channel white; Bank only while held', () {
    const overlay = ControlState(
      mode: InteractionMode.mixer,
      activeBank: 1,
      footMixer: FootMixerSelection(channel: 2),
    );
    final lights = _lights(_empty, overlay);
    expect(lights[PedalButton.track3], PedalLedState.selected);
    expect(lights[PedalButton.track1], isNull);
    expect(lights[PedalButton.bank], isNull);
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

  test('Tuner lights the tuned input, Stop while muted, a later page', () {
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
    expect(lights[PedalButton.undo], isNull);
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
      expect(frame.isLit(held), isTrue);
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
      expect(frame.isLit(held), isTrue);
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

    test('each assignment lights in its own colour; MODE in the mode map, '
        'Bank in its pedal colour', () {
      const stopKey = PedalBindingKey(button: PedalButton.stop);
      final overlay = ControlState(
        mode: InteractionMode.custom,
        activeBank: 1,
        customBank: 1,
        pedalSetup: setup.copyWith(
          leds: const PedalLedMap()
              .withCustomColor(stopKey, PedalLedState.lit, _magenta)
              .withColor(
                InteractionMode.custom,
                PedalLedGroup.mode,
                PedalLedState.current,
                ledGreen,
              ),
        ),
      );
      final frame = projectFrame(
        _empty,
        overlay,
        physicalCustomStates: const {PedalButton.stop: true},
      );
      expect(frame.isLit(PedalButton.stop), isTrue);
      expect(frame.colorFor(PedalButton.stop), _magenta);
      expect(frame.isLit(PedalButton.undo), isFalse);
      expect(frame.colorFor(PedalButton.mode), ledGreen);
      expect(frame.isLit(PedalButton.bank), isTrue);
      // Bank B lit in Bank's own pedal colour.
      expect(
        frame.colorFor(PedalButton.bank),
        const PedalColours().of(PedalButton.bank),
      );
    });

    test('track assignments are coloured per bank', () {
      const bankB = PedalBindingKey(button: PedalButton.track1, bank: 1);
      final leds = const PedalLedMap().withCustomColor(
        bankB,
        PedalLedState.lit,
        _magenta,
      );
      ControlState overlay(int bank) => ControlState(
        mode: InteractionMode.custom,
        activeBank: bank,
        customBank: bank,
        pedalSetup: PedalSetup(leds: leds),
      );
      expect(
        projectFrame(_empty, overlay(0)).colorFor(PedalButton.track1),
        ledWhite,
      );
      expect(
        projectFrame(_empty, overlay(1)).colorFor(PedalButton.track1),
        _magenta,
      );
    });

    test('a held assignment shows its own pressed colour', () {
      const stopKey = PedalBindingKey(button: PedalButton.stop);
      final frame = projectFrame(
        _empty,
        ControlState(
          mode: InteractionMode.custom,
          pedalSetup: setup.copyWith(
            leds: const PedalLedMap().withCustomColor(
              stopKey,
              PedalLedState.pressed,
              _magenta,
            ),
          ),
        ),
        pressed: const {PedalButton.stop, PedalButton.undo},
      );
      expect(frame.isLit(PedalButton.stop), isTrue);
      expect(frame.colorFor(PedalButton.stop), _magenta);
      // An unassigned pedal still lights while held.
      expect(frame.isLit(PedalButton.undo), isTrue);
      expect(frame.colorFor(PedalButton.undo), ledWhite);
    });
  });

  test('every press lights its pedal at once in every mode, MODE included, '
      'in that group pressed colour', () {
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
      if (mode == InteractionMode.custom) continue;
      var leds = const PedalLedMap();
      for (final group in PedalLedGroup.values) {
        leds = leds.withColor(mode, group, PedalLedState.pressed, _magenta);
      }
      final edited = overlay.copyWith(pedalSetup: PedalSetup(leds: leds));
      final frame = projectFrame(
        _empty,
        edited,
        pressed: PedalButton.values.toSet(),
      );
      final unpressed = projectFrame(_empty, edited);
      for (final button in PedalButton.values) {
        expect(frame.isLit(button), isTrue, reason: '$mode $button');
        // A pedal already lit white keeps its white while held: its press
        // is the dark blink, not the flash.
        final white =
            unpressed.isLit(button) && isWhiteLed(unpressed.colorFor(button));
        expect(
          frame.colorFor(button),
          white ? unpressed.colorFor(button) : _magenta,
          reason: '$mode $button',
        );
      }
    }
  });
}
