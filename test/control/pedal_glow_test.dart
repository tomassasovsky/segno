import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/looper/model/interaction_mode.dart';

import '../helpers/pedal_lights.dart';

/// Nothing recorded.
final LooperState _empty = LooperState(
  status: const EngineStatus(
    sampleRate: 48000,
    inputChannels: 2,
    isConnected: true,
    devicePresent: true,
  ),
  tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
);

/// Track 1 plays with an effect and a layer to undo, 2 is muted with its
/// effect off, 3 is stopped, 4 is empty.
final LooperState _recorded = LooperState(
  status: const EngineStatus(
    sampleRate: 48000,
    inputChannels: 2,
    isConnected: true,
    devicePresent: true,
  ),
  tracks: [
    Track(
      state: TrackState.playing,
      lengthFrames: 48000,
      undoDepth: 1,
      peelDepth: 1,
      effects: [BuiltInEffect(type: TrackEffectType.delay)],
    ),
    Track(
      channel: 1,
      state: TrackState.playing,
      lengthFrames: 48000,
      muted: true,
      effects: [BuiltInEffect(type: TrackEffectType.delay)],
      chainEnabled: false,
    ),
    const Track(channel: 2, state: TrackState.stopped, lengthFrames: 48000),
    for (var i = 3; i < 8; i++) Track(channel: i),
  ],
);

const _files = BackingState(
  prepared: [
    BackingItem(digest: 'a', name: 'Groove'),
    BackingItem(digest: 'b', name: 'Blues'),
    BackingItem(digest: 'c', name: 'Old take'),
  ],
  loaded: BackingItem(digest: 'a', name: 'Groove'),
  selected: 'a',
  missing: {'c'},
  player: BackingPlayerState(
    loaded: 'a',
    transport: BackingTransport.playing,
    frames: 48000,
    sampleRate: 48000,
  ),
);

PedalStateFrame _frame(
  LooperState looper,
  ControlState overlay, {
  Set<PedalButton> pressed = const {},
}) => projectFrame(
  looper,
  overlay,
  pressed: pressed,
  tunerStates: overlay.mode == InteractionMode.tuner
      ? {
          for (final MapEntry(:key, :value) in projectFootTuner(
            looper,
            overlay.footTuner,
            overlay.tunerPreferences,
          ).pedals.entries)
            key: value.lit,
        }
      : const {},
  backing: overlay.mode == InteractionMode.backing
      ? FootBackingProjection(
          identical(looper, _empty) ? const BackingState() : _files,
        )
      : null,
);

/// The ten pedals as they stand on the floor's list (Rec/Play, Stop, Undo,
/// Mode, tracks 1 to 4, Clear, Bank): `#` on, `o` dim, `.` dark.
String _floor(PedalStateFrame frame) => [
  for (final button in PedalButton.values)
    if (frame.isOn(button)) '#' else if (frame.isDim(button)) 'o' else '.',
].join();

ControlState _in(InteractionMode mode) => switch (mode) {
  InteractionMode.custom => ControlState(
    mode: mode,
    pedalSetup: PedalSetup.fresh.withCustom(
      PedalButton.track4,
      bank: 0,
      pair: ControlGesturePair.empty,
    ),
  ),
  InteractionMode.mixer => ControlState(
    mode: mode,
    footMixer: const FootMixerSelection(channel: 0),
  ),
  InteractionMode.transpose => ControlState(
    mode: mode,
    footTranspose: const FootTransposeSelection(channels: {0}),
  ),
  _ => ControlState(mode: mode),
};

void main() {
  group('on, dim or dark', () {
    for (final (mode, empty, recorded) in const [
      (InteractionMode.record, '...##.....', '#..##.....'),
      (InteractionMode.mute, '...#......', '#..##oo...'),
      (InteractionMode.fx, '...#......', '#..##o....'),
      (InteractionMode.custom, '...#......', '#..#......'),
      (InteractionMode.mixer, '...##.....', '...##.....'),
      (InteractionMode.fade, '...#......', '...#ooo...'),
      (InteractionMode.reverse, '...#......', '...#ooo...'),
      (InteractionMode.speed, '...#......', '..##......'),
      (InteractionMode.tempo, '...#.oo...', '...#.oo...'),
      (InteractionMode.transpose, '#..#......', '#..##.....'),
      (InteractionMode.bounce, '...#....#.', '...#....#.'),
      (InteractionMode.backing, '...#......', '#..##.....'),
      (InteractionMode.peel, '...#......', '...##.....'),
      (InteractionMode.tuner, '.#.##.....', '.#.##.....'),
      (InteractionMode.multiply, '...#......', '...##.....'),
      (InteractionMode.divide, '...#......', '...##.....'),
      (InteractionMode.sessions, '...#......', '...#......'),
    ]) {
      test(mode.name, () {
        expect(_floor(_frame(_empty, _in(mode))), empty);
        expect(_floor(_frame(_recorded, _in(mode))), recorded);
      });
    }
  });

  test('Tempo: the click and the count-in are full while on, dim while '
      'off', () {
    const overlay = ControlState(mode: InteractionMode.tempo);
    LooperState at(ClickMode click, int bars) => LooperState(
      transport: TransportState(clickMode: click, countInBars: bars),
    );
    expect(_floor(_frame(at(ClickMode.playRec, 0), overlay)), '...#.#o...');
    expect(_floor(_frame(at(ClickMode.off, 2), overlay)), '...#.o#...');
  });

  test('Fade and Reverse: a track faded out or turned around is full', () {
    const looper = LooperState(
      tracks: [
        Track(state: TrackState.playing, lengthFrames: 48000, reversed: true),
        Track(channel: 1, state: TrackState.overdubbing, lengthFrames: 48000),
        Track(channel: 2, state: TrackState.recording, lengthFrames: 48000),
      ],
    );
    expect(_floor(_frame(looper, _in(InteractionMode.reverse))), '...##o....');
    expect(_floor(_frame(looper, _in(InteractionMode.fade))), '...#oo....');
  });

  test('Mute: a stopped track is dim while others play and while it would '
      'not come back, and full while it would', () {
    const looper = LooperState(
      tracks: [Track(state: TrackState.stopped, lengthFrames: 48000)],
    );
    const parked = ControlState(mode: InteractionMode.mute);
    expect(_frame(looper, parked).isDim(PedalButton.track1), isTrue);
    expect(
      _frame(
        looper,
        const ControlState(mode: InteractionMode.mute, parkedResume: {0}),
      ).isOn(PedalButton.track1),
      isTrue,
    );
  });

  test('Transpose: Rec/Play is dim while Transpose is off', () {
    final frame = _frame(
      const LooperState(transposeBypass: true),
      _in(InteractionMode.transpose),
    );
    expect(frame.isDim(PedalButton.recPlay), isTrue);
  });

  test('Tuner: Stop is dim while the input is not muted', () {
    final frame = _frame(
      _recorded,
      const ControlState(
        mode: InteractionMode.tuner,
        footTuner: FootTunerSelection(muted: false),
      ),
    );
    expect(frame.isDim(PedalButton.stop), isTrue);
  });

  test('Bounce: Clear is dim while its option is off, and dark while '
      'it bounces', () {
    PedalStateFrame at(FootBounceStep step) => _frame(
      _recorded,
      ControlState(
        mode: InteractionMode.bounce,
        footBounce: FootBounceSelection(
          step: step,
          keepSources: false,
          destination: 3,
        ),
      ),
    );
    expect(at(FootBounceStep.destination).isDim(PedalButton.clear), isTrue);
    expect(at(FootBounceStep.bouncing).isLit(PedalButton.clear), isFalse);
  });

  group('FX: an assigned pedal', () {
    const own = FxChainTarget(FxAddress(stage: FxStage.track));
    PedalStateFrame frame(
      FxTargetReading? press, {
      FxTargetReading? hold,
      int target = 1,
    }) {
      final reading = (
        lit: press?.sounds ?? false,
        stale: press == null,
        press: press,
        hold: hold,
      );
      return projectFrame(
        _recorded,
        ControlState(
          mode: InteractionMode.fx,
          globalBindings: PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track4, bank: 0),
              target: FxChainTarget(
                FxAddress(stage: FxStage.track, index: target),
              ).canonicalString(),
              holdTarget: own.canonicalString(),
            ),
          ]),
          fxSwitches: {PedalButton.track4: reading},
        ),
        boundChains: {3: reading.lit},
        boundSwitches: {PedalButton.track4: reading},
      );
    }

    const on = (on: true, sounds: true);
    const off = (on: false, sounds: false);

    test('is dim while its effects are off or not heard', () {
      expect(frame(on).isOn(PedalButton.track4), isTrue);
      expect(frame(off).isDim(PedalButton.track4), isTrue);
      expect(
        frame((on: true, sounds: false)).isDim(PedalButton.track4),
        isTrue,
      );
    });

    test('is dark over a chain with no effects', () {
      expect(frame(off, target: 2).isLit(PedalButton.track4), isFalse);
    });

    test('follows its Hold when the Press target is gone, and is dark with '
        'both gone', () {
      expect(frame(null, hold: off).isDim(PedalButton.track4), isTrue);
      expect(frame(null).isLit(PedalButton.track4), isFalse);
    });
  });

  test('FX: a track whose take brought effects is on or off by them, its own '
      'board empty', () {
    PedalStateFrame at({required bool on}) => _frame(
      LooperState(
        tracks: [
          Track(
            state: TrackState.playing,
            lengthFrames: 48000,
            lanes: [
              Lane(
                lengthFrames: 48000,
                effects: [BuiltInEffect(type: TrackEffectType.delay)],
                chainEnabled: on,
              ),
            ],
          ),
        ],
      ),
      const ControlState(mode: InteractionMode.fx),
    );
    expect(at(on: true).isOn(PedalButton.track1), isTrue);
    expect(at(on: false).isDim(PedalButton.track1), isTrue);
  });

  test('a dim light is dimmer than the same pedal on or held', () {
    for (final mode in InteractionMode.values) {
      final frame = _frame(_recorded, _in(mode));
      final held = _frame(
        _recorded,
        _in(mode),
        pressed: PedalButton.values.toSet(),
      );
      for (final button in PedalButton.values) {
        expect(held.isOn(button), isTrue, reason: '$mode ${button.name}');
        if (!frame.isDim(button)) continue;
        final glow = frame.colorFor(button);
        final full = held.colorFor(button);
        expect(
          glow.r + glow.g + glow.b,
          lessThan(full.r + full.g + full.b),
          reason: '$mode ${button.name}',
        );
      }
    }
  });

  test('a dim light is half the colour the pedal lights in, chosen ones '
      'included', () {
    const chosen = PedalColor(200, 40, 0);
    final overlay = ControlState(
      mode: InteractionMode.mute,
      pedalSetup: const PedalSetup().copyWith(
        leds: const PedalLedMap().withColour(PedalLight.playing, chosen),
      ),
    );
    final frame = _frame(_recorded, overlay);
    expect(frame.colorFor(PedalButton.track1), chosen);
    expect(frame.colorFor(PedalButton.track2), const PedalColor(100, 20, 0));
  });
}
