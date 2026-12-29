import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/control/model/foot_transpose.dart';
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
  TempoState tempoSettings = const TempoState(
    clickModeReady: true,
    recordStartReady: true,
  ),
}) => projectFrame(
  looper,
  overlay,
  pressed: pressed,
  fadeDurations: FadeDurations(),
  tempoSettings: tempoSettings,
  backing: overlay.mode == InteractionMode.backing
      ? FootBackingProjection(
          identical(looper, _empty) ? const BackingState() : _files,
        )
      : null,
);

/// The ten pedals as they stand on the floor's list (Rec/Play, Stop, Undo,
/// Mode, tracks 1 to 4, Clear, Bank): `#` on, `o` glowing, `.` dark.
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
  group('on, glowing or dark', () {
    for (final (mode, empty, recorded) in const [
      (InteractionMode.record, 'o..##ooo.o', '#oo##ooooo'),
      (InteractionMode.mute, '...#.....o', '#oo##oo.oo'),
      (InteractionMode.fx, 'o..#.....o', '#oo##o...o'),
      (InteractionMode.custom, 'ooo#ooo.oo', '#oo#ooo.oo'),
      (InteractionMode.mixer, 'o..##....o', 'ooo##oo.oo'),
      (InteractionMode.fade, 'o.o#....oo', 'ooo#ooo.oo'),
      (InteractionMode.reverse, 'o..#.....o', 'oo.#ooo..o'),
      (InteractionMode.speed, 'o..#......', 'oo##oooo..'),
      (InteractionMode.tempo, 'o.o#ooo.o.', 'ooo#ooo.o.'),
      (InteractionMode.transpose, '#..#.....o', '#oo##oo.oo'),
      (InteractionMode.quantize, 'o..#oooo.o', '#oo##ooooo'),
      (InteractionMode.bounce, '...#....#o', '...#ooo.#o'),
      (InteractionMode.backing, '...#......', '#oo##o..oo'),
      (InteractionMode.peel, 'o..#.....o', 'oo.##....o'),
      (InteractionMode.tuner, '.oo#oo..o.', '.oo#oo..o.'),
      (InteractionMode.multiply, 'o..#oooo.o', 'ooo##ooooo'),
      (InteractionMode.divide, 'o..#oooo.o', 'ooo##ooooo'),
      (InteractionMode.sessions, 'o.o#......', 'ooo#......'),
    ]) {
      test(mode.name, () {
        expect(_floor(_frame(_empty, _in(mode))), empty);
        expect(_floor(_frame(_recorded, _in(mode))), recorded);
      });
    }
  });

  test('Tempo: the click and the count-in are on, and a locked tempo or '
      'setting is dark', () {
    const running = EngineStatus(isConnected: true, devicePresent: true);
    LooperState at(double bpm, [TempoFollowState? follow]) => LooperState(
      status: running,
      transport: TransportState(
        tempoBpm: bpm,
        tempoSource: TempoSource.manual,
        clickMode: ClickMode.playRec,
        countInBars: 2,
      ),
      tempoFollow: follow ?? TempoFollowState.free,
    );
    const overlay = ControlState(mode: InteractionMode.tempo);
    expect(_floor(_frame(at(120), overlay)), 'o.o#o##oo.');
    // At a limit the pedal's other gesture still works.
    expect(_floor(_frame(at(300), overlay)), 'o.o#o##oo.');
    expect(_floor(_frame(at(30), overlay)), 'o..#o##oo.');
    expect(
      _floor(_frame(at(120, TempoFollowState.busy), overlay)),
      'o..#.##...',
    );
    expect(
      _floor(
        _frame(
          const LooperState(status: running),
          overlay,
          tempoSettings: const TempoState(),
        ),
      ),
      'o.o#o...o.',
    );
    // Stopped, only what the app itself keeps still changes.
    expect(
      _floor(
        _frame(
          const LooperState(
            transport: TransportState(
              tempoBpm: 120,
              tempoSource: TempoSource.manual,
            ),
          ),
          overlay,
        ),
      ),
      'o..#.oo...',
    );
  });

  test('a glow is dimmer than the same pedal on or held', () {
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

  test('a glow is half the colour the pedal lights in, chosen ones '
      'included', () {
    const chosen = PedalColor(200, 40, 0);
    final overlay = ControlState(
      pedalSetup: const PedalSetup().copyWith(
        leds: const PedalLedMap().withColour(PedalLight.selected, chosen),
      ),
    );
    final frame = _frame(_recorded, overlay);
    expect(frame.colorFor(PedalButton.track1), chosen);
    expect(frame.colorFor(PedalButton.track2), const PedalColor(100, 20, 0));
  });

  test('Record: Clear is dark for a track only armed, and glows for one '
      'undone to empty', () {
    PedalStateFrame frame(Track track) =>
        _frame(LooperState(tracks: [track]), const ControlState());
    expect(frame(const Track(pending: true)).isLit(PedalButton.clear), isFalse);
    expect(frame(const Track(redoDepth: 1)).isDim(PedalButton.clear), isTrue);
  });

  test('Undo glows for a track that holds only its first take, on Tracks '
      'and in Multiply: it empties it', () {
    const take = LooperState(
      status: EngineStatus(isConnected: true, devicePresent: true),
      tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
    );
    for (final mode in [InteractionMode.record, InteractionMode.multiply]) {
      expect(
        _frame(take, _in(mode)).isDim(PedalButton.undo),
        isTrue,
        reason: mode.name,
      );
    }
  });

  test('Record: Undo glows for a layer to bring back too', () {
    final frame = _frame(
      const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000, redoDepth: 1),
        ],
      ),
      const ControlState(),
    );
    expect(frame.isDim(PedalButton.undo), isTrue);
  });

  test('Record: Stop is dark once the armed track is stopped and muted', () {
    final frame = _frame(
      const LooperState(
        tracks: [
          Track(state: TrackState.stopped, lengthFrames: 48000, muted: true),
        ],
      ),
      const ControlState(),
    );
    expect(frame.isLit(PedalButton.stop), isFalse);
  });
}
