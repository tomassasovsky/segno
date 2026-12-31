import 'package:companion_protocol/companion_protocol.dart';

import 'drawn_edit.dart';

/// The controls of the pedals of the drawing: where each is in the console's
/// list, its name, and where it stands at first.
const Map<String, List<(int, String, double)>> _controls = {
  'Compressor': [
    (0, 'Threshold', .292),
    (1, 'Ratio', .5),
    (2, 'Attack', .692),
    (3, 'Release', .4),
    (4, 'Make-up', .053),
  ],
  'Four-band EQ': [
    (1, 'Low', .517),
    (4, 'Mid', .478),
    (5, 'Mid frequency', .346),
    (10, 'High', .519),
  ],
  'Chorus': [(0, 'Rate', .45), (1, 'Depth', .21), (2, 'Mix', .5)],
  'Delay': [
    (0, 'Time', .54),
    (1, 'Feedback', .35),
    (2, 'Mix', .232),
    (4, 'Frequency', .25),
  ],
  'Modulation': [
    (0, 'Rate', .38),
    (1, 'Depth', .259),
    (2, 'Mix', .111),
    (3, 'Mode', 0),
  ],
  'Reverb': [
    (0, 'Length', .25),
    (1, 'Mix', .233),
    (2, 'Room', .5),
    (4, 'Lo/Hi', .771),
    (5, 'Tail', .3),
    (6, 'Density', 1),
  ],
  'Overdrive': [(0, 'Drive', .09), (1, 'Tone', .5), (2, 'Level', .5)],
};

/// The looks on each track of the drawing.
const Map<int, List<String>> _looks = {
  drums: ['Compressor', 'Four-band EQ'],
  bass: ['Compressor'],
  guitar: ['Chorus', 'Delay'],
  keys: ['Modulation', 'Reverb'],
  4: [],
  5: ['Reverb'],
  voice: ['Compressor', 'Reverb'],
};

/// What the console calls [track] of the drawing.
String placeOf(int track) => track == voice ? 'input:0' : 'track:$track';

const _noSound = BoardSound(changed: false);

/// The slot of the pedal that looks as [look] on [track].
String slotOf(int track, String look) => '$track-$look';

PedalInfo _pedal(String slot, String look, String chain) => PedalInfo(
  slot: slot,
  chain: chain,
  look: look,
  name: look,
  plugin: false,
  controls: [
    for (final (index, label, rest) in _controls[look]!)
      PedalControl(index: index, label: label, rest: rest, face: true),
  ],
);

String _textOf(double setting) => '${(setting * 100).round()}%';

PedalSettings _settings(String look, {bool on = true}) => PedalSettings(
  on: on,
  values: {
    for (final (index, _, rest) in _controls[look]!)
      index: KnobValue(rest, _textOf(rest)),
  },
);

/// The boards of the take as it was played. A foot pressed the delay of the
/// guitar when the first chorus began.
final Map<String, TakeBoard> drawnBoards = {
  for (final MapEntry(key: track, value: looks) in _looks.entries)
    placeOf(track): TakeBoard(
      board: BoardInfo(
        sound: _noSound,
        runs: [
          BoardRun(
            chains: [placeOf(track)],
            pedals: [
              for (final look in looks)
                _pedal(slotOf(track, look), look, placeOf(track)),
            ],
          ),
        ],
      ),
      knobs: KnobsInfo({
        for (final look in looks)
          slotOf(track, look): _settings(look, on: look != 'Delay'),
      }),
      presses: [
        if (looks.contains('Delay'))
          PedalPress(frame: 3 * round, slot: slotOf(track, 'Delay'), on: true),
      ],
    ),
};

/// The board of the guitar when two inputs were recorded to it, each through a
/// pedal of its own.
final TakeBoard twoInputs = TakeBoard(
  board: BoardInfo(
    sound: _noSound,
    runs: [
      for (final (lane, input, look) in [(0, 4, 'Chorus'), (1, 5, 'Overdrive')])
        BoardRun(
          input: input,
          chains: ['loop:$guitar:$lane'],
          pedals: [_pedal(slotOf(guitar, look), look, 'loop:$guitar:$lane')],
        ),
      const BoardRun(chains: ['track:$guitar'], pedals: []),
    ],
  ),
  knobs: KnobsInfo({
    for (final look in ['Chorus', 'Overdrive'])
      slotOf(guitar, look): _settings(look),
  }),
);

/// What the console says to other pedals on [track] of the drawing.
TakeBoard answeredBoard(
  String track,
  Map<String, List<TakePedal>> chains, {
  Map<String, TakeBoard>? of,
}) {
  final boards = of ?? drawnBoards;
  final own = boards[track]!;
  final infos = {
    for (final run in own.board.runs)
      for (final pedal in run.pedals) pedal.slot: pedal,
  };
  final asked = [
    for (final MapEntry(key: chain, value: pedals) in chains.entries)
      for (final pedal in pedals) (chain: chain, pedal: pedal),
  ];
  String lookOf(TakePedal pedal) => pedal.look ?? infos[pedal.slot]!.look;
  final isOwn =
      PedalsAsk(chains) ==
      PedalsAsk({
        for (final run in own.board.runs)
          for (final chain in run.chains)
            chain: [for (final pedal in run.pedals) TakePedal(pedal.slot)],
      });
  final name = 'sound-${PedalsAsk(chains).hashCode.toUnsigned(32)}';
  return TakeBoard(
    board: BoardInfo(
      sound: _noSound,
      runs: [
        BoardRun(
          chains: [track],
          pedals: [
            for (final (:chain, :pedal) in asked)
              _pedal(pedal.slot, lookOf(pedal), chain),
          ],
        ),
      ],
    ),
    knobs: KnobsInfo({
      for (final (chain: _, :pedal) in asked)
        pedal.slot: () {
          final rest = own.knobs.pedals[pedal.slot] ?? _settings(lookOf(pedal));
          return PedalSettings(
            on: pedal.on ?? rest.on,
            values: {
              ...rest.values,
              for (final MapEntry(key: index, :value) in pedal.values.entries)
                index: KnobValue(value, _textOf(value)),
            },
          );
        }(),
    }),
    presses: [
      for (final press in own.presses)
        if (asked.any(
          (it) => it.pedal.slot == press.slot && it.pedal.on == null,
        ))
          press,
    ],
    sound: isOwn ? null : RemadeNames(played: name, unmuted: '$name-unmuted'),
  );
}

/// The pedals that there are, as far as a test needs them.
const ShelfInfo drawnShelf = ShelfInfo(
  groups: [
    PedalGroup(
      name: 'Drive',
      pedals: [PedalChoice(look: 'Overdrive', name: 'Overdrive')],
    ),
    PedalGroup(
      name: 'Reverb',
      pedals: [PedalChoice(look: 'Reverb', name: 'Reverb')],
    ),
    PedalGroup(
      name: 'Tone',
      pedals: [PedalChoice(look: 'Four-band EQ', name: 'Four-band EQ')],
    ),
  ],
  families: [],
  saved: [],
);
