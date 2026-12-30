import 'package:companion_protocol/companion_protocol.dart';

import '../playing/scripted_console.dart';

/// What the console's own kits play.
const List<PadInfo> drumPads = [
  PadInfo(note: 36, kind: PadKind.kick),
  PadInfo(note: 38, kind: PadKind.snare),
  PadInfo(note: 39, kind: PadKind.clap),
  PadInfo(note: 42, kind: PadKind.hat),
];

/// What a kit of the player's own samples plays.
const List<PadInfo> samplePads = [
  PadInfo(note: 60, kind: PadKind.pad1),
  PadInfo(note: 62, kind: PadKind.pad2),
  PadInfo(note: 64, kind: PadKind.pad3),
  PadInfo(note: 65, kind: PadKind.pad4),
  PadInfo(note: 67, kind: PadKind.pad5),
  PadInfo(note: 69, kind: PadKind.pad6),
  PadInfo(note: 71, kind: PadKind.pad7),
  PadInfo(note: 72, kind: PadKind.pad8),
];

const KitInfo drumKit = KitInfo(
  id: 'kit-1',
  input: 32,
  name: 'Drum kit',
  sound: 'drums',
  pads: drumPads,
);

/// Its sound is none of those that the console offers.
const KitInfo sampleKit = KitInfo(
  id: 'kit-2',
  input: 33,
  name: 'My samples',
  sound: 'impulse',
  pads: samplePads,
);

/// A [ScriptedConsole] with drum kits, for the Beat page.
class BeatConsole extends ScriptedConsole {
  new({List<KitInfo> kits = const [drumKit]}) {
    rig();
    transport();
    signature();
    instruments(kits);
    click();
    input(32);
    input(33, gain: 1);
  }

  /// What was changed with a step back, and the step.
  final List<(Command, Command)> edited = [];

  @override
  Future<CommandAnswer> edit(Command command, {required Command back}) {
    edited.add((command, back));
    return Future.syncValue(answer(command));
  }

  void signature({
    int beats = 4,
    int unit = 4,
    bool isLocked = false,
    bool playing = true,
  }) => say(
    StateKeys.transport,
    TransportInfo(
      playing: playing,
      canPlay: !playing,
      canStop: playing,
      bpm: 96,
      numerator: beats,
      denominator: unit,
      loopBars: 4,
      countingIn: false,
      tempoLocked: false,
      externalClock: false,
      signatureLocked: isLocked,
    ),
  );

  void instruments(List<KitInfo> kits, {bool canAdd = true}) => say(
    StateKeys.instruments,
    InstrumentsInfo(
      kits: kits,
      sounds: const [
        KitSound(id: 'drums', name: 'Drums'),
        KitSound(id: 'electronic-drums', name: 'Electronic drums'),
      ],
      canAdd: canAdd,
    ),
  );

  void click({
    ClickMode mode = ClickMode.rec,
    double gain = 1,
    RecordTiming timing = RecordTiming.loopStart,
  }) => say(StateKeys.click, ClickInfo(mode: mode, gain: gain, timing: timing));

  void input(
    int id, {
    double gain = .8,
    bool muted = false,
    InputHeard heard = InputHeard.on,
  }) => say(
    StateKeys.input(id),
    InputInfo(
      name: 'Drum kit',
      source: InputSource.instrument,
      pair: false,
      gain: gain,
      pan: 0,
      muted: muted,
      heard: heard,
      looks: const [],
    ),
  );
}
