import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';

/// Every message of version 2, by the name of its file in `fixtures/v2`.
final Map<String, ClientMessage> clientExamples = {
  'client_hello': const ClientHello(app: '1.0.0', language: 'es'),
  'client_watch': const Watch(CompanionPage.sounds, board: 'track:0'),
  'client_clock': const ClockAsk(81200344),
  'client_bye': const ClientBye(),
  for (final command in commandExamples)
    'do_${command.kind}': Do(
      id: 12,
      revision: 3,
      at: 81200344,
      command: command,
    ),
};

/// Every command, with fields that tell each other apart.
const List<Command> commandExamples = [
  SetTrackLevel(channel: 1, gain: 0.75),
  SetTrackPan(channel: 2, pan: -0.5),
  SetTrackMute(channel: 3, muted: true),
  SetInputLevel(input: 32, gain: 0.5),
  SetInputPan(input: 1, pan: 0.25),
  SetInputMute(input: 0, muted: true),
  SetInputRecords(input: 1, channel: 4, on: true),
  SetInputHeard(input: 1, heard: InputHeard.auto),
  SetMonitorThrough(channel: 0, mode: MonitorThrough.recording),
  SetTrackSolo(channel: 0, solo: true),
  SetPlaysIn(source: 'input:32', output: 1, on: true),
  SetOutputLevel(output: 1, gain: 0.75),
  SetOutputPan(output: 1, pan: -0.5),
  SetOutputMute(output: 1, muted: true),
  SetOutputMono(output: 1, mono: true),
  SetBackingLevel(1.25),
  SetBackingPan(0.5),
  SetClickPan(-0.25),
  RenameSpot(spot: 'track:2', name: 'Lead'),
  SetTrails(spot: 'input:0', on: false),
  SetFadeTime(channel: 2, time: 0.5),
  SetFadeUnit(FadeUnit.seconds),
  SetTrackReversed(channel: 1, reversed: true),
  SetFootswitch(chain: 'loop:0:1', slot: 's3', to: 'console:4'),
  SetTempo(92.5),
  SetSignature(numerator: 6, denominator: 8),
  ScaleLoopBars(twice: true),
  SetClickMode(ClickMode.recFirst),
  SetClickLevel(1.5),
  SetRecordTiming(RecordTiming.loopStart),
  SetTrackTiming(channel: 1, timing: RecordTiming.bar),
  SetTakeStart(countIn: 2, onSound: false),
  SetSecondPress(overdubs: true),
  SetLoopLength(channel: 1, bars: 8),
  SetLayerFade(channel: 1, percent: 30),
  SetTrackStart(TrackStart.aligned),
  SetTrackStop(TrackStop.fade),
  SetStopInTracks(StopInTracks.stop),
  SetPlaysOnce(channel: 1, once: true),
  SetFollowsTempo(channel: 1, follows: false),
  SetPitchMode(channel: 1, pitch: PitchMode.followsSpeed),
  SetQuantize(
    channel: 1,
    quantize: LoopQuantize(LoopQuantizeNote.eighthTriplet, amount: 50),
  ),
  SetLoopMode(LooperMode.multi, agreed: ModeSwitch(stops: true, clears: {1})),
  SetTimingSource(1, stops: true),
  SetRhythmTrack(channel: 1, rhythm: true),
  Play(),
  Stop(),
  HitPad(kit: 'kit-1', note: 36, velocity: 110),
  AddKit('drum-909'),
  SetKitSound(kit: 'kit-1', sound: 'drum-808'),
  SetPedalOn(chain: 'loop:0:1', slot: '1f2e3d4c-2', on: false),
  SetKnob(chain: 'track:0', slot: '1f2e3d4c-2', index: 4, setting: 0.625),
  AddPedal(chain: 'input:0', index: 2, look: 'Spring reverb'),
  RemovePedal(chain: 'input:0', slot: '1f2e3d4c-3'),
  MovePedal(chain: 'loop:0:0', slot: '1f2e3d4c-4', to: 'track:0', index: 1),
  SwapPedal(chain: 'input:0', slot: '1f2e3d4c-3', look: 'Echo'),
  CopyPedal(chain: 'input:0', slot: '1f2e3d4c-3', to: 'output:1'),
  ResetPedal(chain: 'input:0', slot: '1f2e3d4c-3'),
  SetPedalOnBeat(chain: 'input:0', slot: '1f2e3d4c-3', onBeat: true),
  LoadSound(spot: 'track:0', sound: 'vocal-close-reverb'),
  SaveSound(spot: 'track:0', name: 'My voice', replacing: 'mine-1'),
  RenameSound(
    spot: 'track:0',
    sound: 'mine-1',
    name: 'Big voice',
    replacing: 'mine-2',
  ),
  DeleteSound('mine-1'),
  SetEffectsOn(spot: 'input:0', on: false),
  UndoEdit('u7'),
  OpenSession('paper-lanterns', interrupt: true),
];

/// Every message of the console.
final Map<String, ServerMessage> serverExamples = {
  'server_welcome': const Welcome(consoleName: 'Segno', boot: 'b7c1'),
  'server_snapshot': Snapshot(revision: 3, state: stateExamples),
  'server_patch': Patch(
    revision: 3,
    state: {
      StateKeys.click: stateExamples[StateKeys.click],
      StateKeys.input(1): null,
    },
  ),
  'server_result_ok': const Result(id: 12, answer: CommandAnswer.ok()),
  'server_result_undo': const Result(
    id: 13,
    answer: CommandAnswer.ok(reason: CommandReason.notSaved, undo: 'u7'),
  ),
  'server_result_refused': const Result(
    id: 14,
    answer: CommandAnswer.refused(CommandReason.wouldInterrupt),
  ),
  'server_result_failed': const Result(
    id: 15,
    answer: CommandAnswer.failed(CommandReason.notSaved),
  ),
  'server_meters': const Meters(
    LiveLevels(tracks: [0, 128, 255], inputs: {0: 12, 32: 200}),
  ),
  'server_anchors': const Anchors(
    at: 81200344,
    loop: LoopAnchor(at: 81200344, position: 0.25, lapMicros: 8000000),
    tracks: {
      0: LoopAnchor(at: 81200344, position: 0.125, lapMicros: 16000000),
      2: LoopAnchor(
        at: 81200344,
        position: 0.5,
        lapMicros: 4000000,
        running: false,
        reversed: true,
      ),
    },
  ),
  'server_wave': Wave(channel: 1, peaks: Uint8List.fromList([0, 64, 128, 255])),
  'server_clock': const ClockReply(t1: 81200344, t2: 5000120, t3: 5000180),
  'server_bye': const ServerBye(ByeReason.wrongVersion, protocol: 2),
};

/// Every state value, under a key of its own.
final Map<String, StateValue> stateExamples = {
  StateKeys.rig: const RigInfo(
    running: true,
    starting: false,
    mode: LooperMode.multi,
    takeArmed: false,
    busy: false,
    trackCount: 8,
  ),
  StateKeys.transport: const TransportInfo(
    playing: true,
    canPlay: false,
    canStop: true,
    bpm: 92,
    loopBpm: 92.03,
    numerator: 4,
    denominator: 4,
    loopBars: 4,
    countingIn: false,
    tempoLocked: true,
    externalClock: false,
    signatureLocked: true,
    canHalve: true,
    canDouble: true,
  ),
  StateKeys.click: const ClickInfo(
    mode: ClickMode.rec,
    gain: 0.8,
    timing: RecordTiming.bar,
  ),
  StateKeys.track(0): const TrackInfo(
    name: 'Voz baja',
    state: TrackState.playing,
    gain: 1,
    pan: -0.25,
    muted: false,
    parked: false,
    inputs: [0, 32],
    locked: false,
    looks: [
      LookInfo(look: 'Reverb', on: true),
      LookInfo(look: 'Echo', on: false),
    ],
  ),
  StateKeys.input(1): const InputInfo(
    name: 'Guitar',
    source: InputSource.guitar,
    pair: false,
    gain: 0.5,
    pan: 0.5,
    muted: false,
    heard: InputHeard.auto,
    looks: [LookInfo(look: 'Overdrive', on: true)],
  ),
  StateKeys.routing: const RoutingInfo(
    outputs: [
      OutputInfo(id: 0, name: 'Front', jacks: 'Outputs 1–2'),
      OutputInfo(id: 1, name: 'Output 3', jacks: 'Output 3'),
    ],
    plays: {
      'input:32': [],
      'track:0': [0, 1],
      'backing': [0],
      'click': [1],
    },
  ),
  StateKeys.output(1): const OutputMixInfo(
    gain: 0.75,
    pan: -0.5,
    muted: false,
    mono: true,
  ),
  StateKeys.listen: const ListenInfo([
    TrackListen(solo: false, through: MonitorThrough.armed),
    TrackListen(solo: true, through: MonitorThrough.off),
  ]),
  StateKeys.sharedBoards: const SharedBoardsInfo({
    'allTracks': [LookInfo(look: 'Comp', on: true)],
    'output:1': [],
  }),
  StateKeys.backing: const BackingInfo(gain: 1.25, pan: 0.5),
  StateKeys.clickPan: const ClickPanInfo(pan: -0.25),
  StateKeys.fade: const FadeInfo(unit: FadeUnit.loops, time: 1, own: {2: 0.25}),
  StateKeys.directions: const DirectionsInfo([
    TrackDirection(reversed: true, canTurn: true),
    TrackDirection(reversed: false, canTurn: false),
  ]),
  StateKeys.trails: const TrailsInfo({
    'input:0': Trails.off,
    'track:0': Trails.mixed,
  }),
  StateKeys.recording: const RecordingInfo(
    ownTimings: {1: RecordTiming.bar},
    countIn: 2,
    onSound: false,
    overdubs: true,
    bars: 4,
    ownBars: {1: 8},
    end: FirstLoopEnd.byItself,
    fade: 10,
    ownFades: {1: 30},
  ),
  StateKeys.playback: const PlaybackInfo(
    start: TrackStart.aligned,
    stop: TrackStop.end,
    stopInTracks: StopInTracks.mute,
    once: false,
    ownOnce: {1: true},
    follows: true,
    ownFollows: {1: false},
    pitch: PitchMode.unchanged,
    ownPitches: {1: PitchMode.followsSpeed},
    quantize: LoopQuantize.off,
    ownQuantizes: {1: LoopQuantize(LoopQuantizeNote.sixteenth, amount: 75)},
    missingBeat: MissingBeat.song,
  ),
  StateKeys.loopModes: const LoopModesInfo(
    switches: {
      LooperMode.multi: ModeSwitch(stops: true, clears: {1}),
      LooperMode.free: ModeSwitch(),
    },
    lengths: {0: LoopLength(seconds: 8, bars: 4), 1: LoopLength(seconds: 5.5)},
    source: 0,
    sources: {0: true, 1: true},
    rhythm: {0},
  ),
  StateKeys.footswitches: const FootswitchesInfo([
    FootswitchInfo(
      id: 'console:0',
      name: '1',
      plugged: true,
      turns: [FootswitchTurn(chain: 'track:0')],
    ),
    FootswitchInfo(
      id: 'ctrl1:0',
      name: 'CTRL 1',
      plugged: false,
      turns: [
        FootswitchTurn(chain: 'loop:0:1', slot: 's3'),
        FootswitchTurn(chain: 'input:0'),
      ],
    ),
  ]),
  StateKeys.board('track:0'): const BoardInfo(
    sound: BoardSound(
      id: 'vocal-close-reverb',
      name: 'Close Reverb',
      changed: true,
    ),
    runs: [
      BoardRun(
        input: 0,
        chains: ['loop:0:0', 'track:0'],
        pedals: [
          PedalInfo(
            slot: '1f2e3d4c-1',
            chain: 'loop:0:0',
            look: 'Reverb',
            name: 'Reverb',
            plugin: false,
            controls: [
              PedalControl(index: 0, label: 'Length', rest: 0.5, face: true),
              PedalControl(
                index: 2,
                label: 'Room',
                rest: 0,
                face: false,
                choices: ['Hall', 'Plate'],
              ),
            ],
          ),
        ],
      ),
    ],
  ),
  StateKeys.knobs('track:0'): const KnobsInfo({
    '1f2e3d4c-1': PedalSettings(
      on: true,
      values: {0: KnobValue(0.625, '2.4 s'), 2: KnobValue(1, 'Plate')},
      onBeat: false,
    ),
  }),
  StateKeys.shelf: const ShelfInfo(
    groups: [
      PedalGroup(
        name: 'Drive',
        pedals: [PedalChoice(look: 'Overdrive', name: 'Overdrive')],
      ),
    ],
    families: [
      SoundFamily(
        name: 'Vocal',
        sounds: [
          SoundInfo(
            id: 'vocal-close-reverb',
            name: 'Close Reverb',
            looks: [LookInfo(look: 'Reverb', on: true)],
          ),
        ],
      ),
    ],
    saved: [SoundInfo(id: 'mine-1', name: 'My voice', looks: [])],
  ),
  StateKeys.instruments: const InstrumentsInfo(
    kits: [
      KitInfo(
        id: 'kit-1',
        input: 32,
        name: 'Drums',
        sound: 'drum-808',
        pads: [
          PadInfo(note: 36, kind: PadKind.kick),
          PadInfo(note: 60, kind: PadKind.pad1),
        ],
      ),
    ],
    sounds: [KitSound(id: 'drum-808', name: '808')],
    canAdd: true,
  ),
  StateKeys.sessions: const SessionsInfo(
    current: 'paper-lanterns',
    currentName: 'Paper Lanterns',
    status: SessionsStatus.failed,
    error: 'audioDamaged',
    failed: 'harbour',
    items: [
      SessionItem(
        id: 'paper-lanterns',
        name: 'Paper Lanterns',
        tracks: 4,
        bpm: 92,
        numerator: 4,
        denominator: 4,
      ),
    ],
  ),
  StateKeys.takes: TakesInfo([
    TakeItem(
      id: 'take-7',
      name: 'Friday',
      at: DateTime.utc(2026, 12, 25, 21, 30),
      seconds: 754.5,
      stems: StemsStatus.coming,
      bytes: 434176000,
    ),
    const TakeItem(
      id: 'take-6',
      name: 'Old one',
      seconds: 12,
      stems: StemsStatus.none,
      bytes: 6912000,
    ),
  ]),
};

/// The body of every route.
final Map<String, WireValue> bodyExamples = {
  'http_hello': const HelloReply(consoleName: 'Segno', pairing: true),
  'http_pair_start_ask': PairStartAsk(Uint8List.fromList([1, 2, 3])),
  'http_pair_started': PairStarted(
    exchangeId: 'exchange-1',
    message: Uint8List.fromList([4, 5, 6]),
  ),
  'http_pair_finish_ask': PairFinishAsk(
    exchangeId: 'exchange-1',
    proof: Uint8List.fromList([7, 8, 9]),
    deviceName: "Ana's tablet",
    installId: 'install-1',
  ),
  'http_pair_finished': PairFinished(
    proof: Uint8List.fromList([10, 11, 12]),
    accepted: const PairAccepted(
      consoleName: 'Segno',
      deviceId: 'device-1',
      token: 'not-a-real-token',
    ),
  ),
  'http_refusal': const RouteRefusal(RouteReason.wrongCode),
  'http_take_files': const TakeFilesReply(
    sampleRate: 48000,
    files: [
      TakeFileInfo(
        name: 'stems/wet/track_1.wav',
        bytes: 1024,
        etag: '"1024-1766700000000000"',
        frames: 256,
      ),
      TakeFileInfo(
        name: 'events.log',
        bytes: 96,
        etag: '"96-1766700000000001"',
      ),
    ],
  ),
  'http_take_pedals': TakePedalsReply({'track:0': _takeBoard}),
  'http_pedals_ask': const PedalsAsk({
    'loop:0:0': [
      TakePedal('1f2e3d4c-1'),
      TakePedal('1f2e3d4c-2', on: false, values: {0: 0.25, 4: 1}),
    ],
    'track:0': [TakePedal('new-1', look: 'Spring reverb')],
  }),
  'http_take_board': _takeBoard,
  'http_remade': const RemadeReply(
    RemadeState.making,
    frames: 960000,
    total: 9216000,
    sampleRate: 48000,
  ),
};

/// The board of the live track 0, as a take would have it.
final _takeBoard = TakeBoard(
  board: stateExamples['board/track:0']! as BoardInfo,
  knobs: stateExamples['knobs/track:0']! as KnobsInfo,
  presses: const [
    PedalPress(frame: 96000, slot: '1f2e3d4c-1', on: false),
    PedalPress(frame: 192000, slot: '1f2e3d4c-1', on: true),
  ],
  sound: const RemadeNames(played: '5d41402a', unmuted: '5d41402a-unmuted'),
);

/// Reads the body [name] of [bodyExamples].
WireValue decodeBody(String name, String body) {
  final json = CompanionCodec.decodeBody(body);
  return switch (name) {
    'http_hello' => HelloReply.fromJson(json),
    'http_pair_start_ask' => PairStartAsk.fromJson(json),
    'http_pair_started' => PairStarted.fromJson(json),
    'http_pair_finish_ask' => PairFinishAsk.fromJson(json),
    'http_pair_finished' => PairFinished.fromJson(json),
    'http_refusal' => RouteRefusal.fromJson(json),
    'http_take_files' => TakeFilesReply.fromJson(json),
    'http_take_pedals' => TakePedalsReply.fromJson(json),
    'http_pedals_ask' => PedalsAsk.fromJson(json),
    'http_take_board' => TakeBoard.fromJson(json),
    'http_remade' => RemadeReply.fromJson(json),
    _ => throw ArgumentError.value(name),
  };
}

/// The file of the state value under [key]: a state value has no type of its
/// own, so its file is `{"key": …, "value": …}`.
String stateFixture(String key) =>
    'state_${key.replaceAll('/', '_').replaceAll(':', '_')}';
