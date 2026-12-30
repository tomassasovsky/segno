import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:settings_repository/settings_repository.dart';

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
  bool fadeReady = true,
  TempoState tempoSettings = const TempoState(
    clickModeReady: true,
    recordStartReady: true,
  ),
}) => projectFrame(
  looper,
  overlay,
  pressed: pressed,
  fadeDurations: fadeReady ? FadeDurations() : null,
  tempoSettings: tempoSettings,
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
  InteractionMode.quantize => ControlState(
    mode: mode,
    footQuantize: const FootQuantizeSelection(channels: {0}),
  ),
  _ => ControlState(mode: mode),
};

void main() {
  group('on, dim or dark', () {
    for (final (mode, empty, recorded) in const [
      (InteractionMode.record, '...##.....', '#..##.....'),
      (InteractionMode.mute, '...#......', '#..##.....'),
      (InteractionMode.fx, '...#.....#', '#..##o...#'),
      (InteractionMode.custom, '...####.##', '#..####.##'),
      (InteractionMode.mixer, '...##....#', '..###...##'),
      (InteractionMode.fade, '..##....#.', '..##ooo.#.'),
      (InteractionMode.reverse, '...#......', '...#ooo...'),
      (InteractionMode.speed, '...#......', '..##oooo..'),
      (InteractionMode.tempo, '..###oo.#.', '..###oo.#.'),
      (InteractionMode.transpose, '#..#......', '#.###...#.'),
      (InteractionMode.quantize, '...#......', '#.###...#.'),
      (InteractionMode.bounce, '...#....#.', '...#....#.'),
      (InteractionMode.backing, '...#......', '#.###o..##'),
      (InteractionMode.peel, '...#......', '...##.....'),
      (InteractionMode.tuner, '.####o..#.', '.####o..#.'),
      (InteractionMode.multiply, '...#......', '...##...#.'),
      (InteractionMode.divide, '...#......', '..###...#.'),
      (InteractionMode.sessions, '..##......', '..##......'),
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
    // Neither can change: what is off is dark, what is on still shows.
    PedalStateFrame locked(ClickMode click) =>
        _frame(at(click, 0), overlay, tempoSettings: const TempoState());
    expect(_floor(locked(ClickMode.off)), '...#......');
    expect(_floor(locked(ClickMode.playRec)), '...#.#....');
  });

  test('Fade: Undo and Clear are dark until the times can be used', () {
    final frame = _frame(_empty, _in(InteractionMode.fade), fadeReady: false);
    expect(_floor(frame), '...#......');
  });

  test('Fade and Reverse: a track turned around is full, and one that cannot '
      'turn around while it overdubs is dark in Reverse', () {
    const looper = LooperState(
      tracks: [
        Track(state: TrackState.playing, lengthFrames: 48000, reversed: true),
        Track(channel: 1, state: TrackState.overdubbing, lengthFrames: 48000),
        Track(channel: 2, state: TrackState.recording, lengthFrames: 48000),
        Track(channel: 3, state: TrackState.playing, lengthFrames: 48000),
      ],
    );
    expect(_floor(_frame(looper, _in(InteractionMode.reverse))), '...##..o..');
    expect(_floor(_frame(looper, _in(InteractionMode.fade))), '..##oo.o#.');
  });

  test('Mute: a stopped track is dark while it would not come back, and full '
      'while it would', () {
    const looper = LooperState(
      tracks: [Track(state: TrackState.stopped, lengthFrames: 48000)],
    );
    const parked = ControlState(mode: InteractionMode.mute);
    expect(_frame(looper, parked).isLit(PedalButton.track1), isFalse);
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

  test('a dim light is half the colour the pedal lights in', () {
    final on = const PedalColours().of(PedalButton.track2)!;
    final frame = _frame(_recorded, _in(InteractionMode.speed));
    expect(
      frame.colorFor(PedalButton.track2),
      PedalColor(on.r ~/ 2, on.g ~/ 2, on.b ~/ 2),
    );
    final twice = LooperState(
      status: _recorded.status,
      tracks: _recorded.tracks,
      speed: SpeedFactor.twice,
    );
    final picked = _frame(twice, _in(InteractionMode.speed));
    expect(picked.colorFor(PedalButton.track2), on);
    expect(picked.isDim(PedalButton.undo), isTrue);
  });
}
