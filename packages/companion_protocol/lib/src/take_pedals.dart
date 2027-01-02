import 'package:companion_protocol/src/state_value.dart';
import 'package:companion_protocol/src/wire.dart';

/// How many seconds of a remade sound one piece holds. The last is shorter.
const int kRemadePieceSeconds = 20;

/// The longest [PedalsAsk] the console reads, in bytes.
const int kMaxPedalsAskBytes = 64 * 1024;

/// The pedals of a take: `GET /takes/<id>/pedals`.
class TakePedalsReply extends WireValue {
  /// Creates a [TakePedalsReply].
  const new(this.tracks);

  /// Reads a [TakePedalsReply].
  factory fromJson(Map<String, Object?> json) {
    final tracks = json.read<Map<String, Object?>>('tracks');
    return TakePedalsReply({
      for (final track in tracks.keys)
        track: tracks.readObject(track, TakeBoard.fromJson),
    });
  }

  /// The boards as the take has them, by the `BoardPlace.text` of the track. A
  /// track whose pedals cannot be changed is not here.
  final Map<String, TakeBoard> tracks;

  @override
  Map<String, Object?> toJson() => {
    'tracks': {
      for (final MapEntry(key: track, :value) in tracks.entries)
        track: value.toJson(),
    },
  };

  @override
  List<Object?> get props => [tracks];
}

/// The pedals a player wants on a track of a take:
/// `POST /takes/<id>/pedals/<track>`. The answer is a [TakeBoard].
class PedalsAsk extends WireValue {
  /// Creates a [PedalsAsk].
  const new(this.chains);

  /// Reads a [PedalsAsk].
  factory fromJson(Map<String, Object?> json) {
    final chains = json.read<Map<String, Object?>>('chains');
    return PedalsAsk({
      for (final chain in chains.keys)
        chain: chains.readObjects(chain, TakePedal.fromJson),
    });
  }

  /// The pedals of every chain of the board in order, by its
  /// `BoardPlace.text`.
  final Map<String, List<TakePedal>> chains;

  @override
  Map<String, Object?> toJson() => {
    'chains': {
      for (final MapEntry(key: chain, value: pedals) in chains.entries)
        chain: [for (final pedal in pedals) pedal.toJson()],
    },
  };

  @override
  List<Object?> get props => [chains];
}

/// One pedal of a [PedalsAsk]. What it does not say is as the take has it.
class TakePedal extends WireValue {
  /// Creates a [TakePedal].
  const new(this.slot, {this.look, this.on, this.values = const {}});

  /// Reads a [TakePedal].
  factory fromJson(Map<String, Object?> json) => TakePedal(
    json.read('slot'),
    look: json.readOrNull('look'),
    on: json.readOrNull('on'),
    values: json['values'] == null
        ? const {}
        : {
            for (final MapEntry(key: index, :value)
                in json.readNumbered<num>('values').entries)
              index: value.isFinite
                  ? value.toDouble()
                  : throw const CompanionFormatException('values'),
          },
  );

  /// Its id on the board. The device makes one for a pedal that it adds.
  final String slot;

  /// The drawing of a pedal that was added, as `PedalChoice.look` has it, or
  /// null for one of the take.
  final String? look;

  /// Whether it is on for the whole track, or null when the player left its
  /// switch alone.
  final bool? on;

  /// Where the controls stand that the player set, 0 to 1, by
  /// `PedalControl.index`. Each stands still for the whole track.
  final Map<int, double> values;

  @override
  Map<String, Object?> toJson() => {
    'slot': slot,
    'look': ?look,
    'on': ?on,
    if (values.isNotEmpty) 'values': numberedJson(values),
  };

  @override
  List<Object?> get props => [slot, look, on, values];
}

/// The board of a track of a take, with the pedals of the take or those of a
/// [PedalsAsk].
class TakeBoard extends WireValue {
  /// Creates a [TakeBoard].
  const new({
    required this.board,
    required this.knobs,
    this.presses = const [],
    this.sound,
  });

  /// Reads a [TakeBoard].
  factory fromJson(Map<String, Object?> json) => TakeBoard(
    board: json.readObject('board', BoardInfo.fromJson),
    knobs: json.readObject('knobs', KnobsInfo.fromJson),
    presses: json.readObjects('presses', PedalPress.fromJson),
    sound: json['sound'] == null
        ? null
        : json.readObject('sound', RemadeNames.fromJson),
  );

  /// The pedals.
  final BoardInfo board;

  /// How they are set when the take begins.
  final KnobsInfo knobs;

  /// The switches that move during the take, in order.
  final List<PedalPress> presses;

  /// What to ask for to hear the track through these pedals, or null when the
  /// files of the take are that.
  final RemadeNames? sound;

  @override
  Map<String, Object?> toJson() => {
    'board': board.toJson(),
    'knobs': knobs.toJson(),
    'presses': [for (final press in presses) press.toJson()],
    'sound': ?sound?.toJson(),
  };

  @override
  List<Object?> get props => [board, knobs, presses, sound];
}

/// A pedal that was switched during a take.
class PedalPress extends WireValue {
  /// Creates a [PedalPress].
  const new({required this.frame, required this.slot, required this.on});

  /// Reads a [PedalPress].
  factory fromJson(Map<String, Object?> json) => PedalPress(
    frame: json.read('frame'),
    slot: json.read('slot'),
    on: json.read('on'),
  );

  /// When, in frames of the take.
  final int frame;

  /// Which pedal.
  final String slot;

  /// Whether it is heard from then on.
  final bool on;

  @override
  Map<String, Object?> toJson() => {'frame': frame, 'slot': slot, 'on': on};

  @override
  List<Object?> get props => [frame, slot, on];
}

/// The names of the sounds of one track through the same pedals. The same
/// pedals always have the same names.
class RemadeNames extends WireValue {
  /// Creates a [RemadeNames].
  const new({required this.played, required this.unmuted});

  /// Reads a [RemadeNames].
  factory fromJson(Map<String, Object?> json) =>
      RemadeNames(played: json.read('played'), unmuted: json.read('unmuted'));

  /// As the track was played.
  final String played;

  /// The same without its mutes, for squares that are brought in.
  final String unmuted;

  @override
  Map<String, Object?> toJson() => {'played': played, 'unmuted': unmuted};

  @override
  List<Object?> get props => [played, unmuted];
}

/// How far a remade sound is.
enum RemadeState {
  /// The console does not know its pedals, or not any more: send them again.
  unknown,

  /// It waits its turn.
  waiting,

  /// It is being made. The pieces that are ready can be fetched.
  making,

  /// It is whole.
  ready,

  /// It could not be made.
  failed,

  /// The console has no room for it.
  noRoom,
}

/// How far a remade sound is: `GET /takes/<id>/remade/<track>/<name>`. Asking
/// puts it in the queue.
class RemadeReply extends WireValue {
  /// Creates a [RemadeReply].
  const new(this.state, {this.frames = 0, this.total = 0, this.sampleRate = 0});

  /// Reads a [RemadeReply].
  factory fromJson(Map<String, Object?> json) => RemadeReply(
    json.readEnum('state', RemadeState.values),
    frames: json.read('frames'),
    total: json.read('total'),
    sampleRate: json.read('sampleRate'),
  );

  /// How far it is.
  final RemadeState state;

  /// How many frames from the start are ready.
  final int frames;

  /// How many it will have.
  final int total;

  /// Its sample rate, in Hz.
  final int sampleRate;

  @override
  Map<String, Object?> toJson() => {
    'state': state.name,
    'frames': frames,
    'total': total,
    'sampleRate': sampleRate,
  };

  @override
  List<Object?> get props => [state, frames, total, sampleRate];
}
