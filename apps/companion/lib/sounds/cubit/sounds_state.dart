part of 'sounds_cubit.dart';

/// The tracks and the inputs, and the board of the one that is chosen.
class const SoundsState({
  /// The inputs, by their ids and in the order of the console.
  final Map<int, InputInfo> inputs = const {},

  /// The tracks, by their channels.
  final Map<int, TrackInfo> tracks = const {},

  /// Which start of the console and which of the sessions it loaded since the
  /// boards belong to. Null before the first link.
  final ({String boot, int revision})? session,

  /// Whose board shows. Null until the console says what there is.
  final BoardPlace? spot,

  /// Its pedals. One that was moved is in its new place at once, and back in
  /// the old one when the console refuses.
  final BoardInfo? board,
  final KnobsInfo? knobs,

  /// Of a track that several inputs record to: the one whose cable shows, as
  /// the player chose it.
  final int? pickedInput,

  /// Whether the music plays.
  final bool isPlaying = false,

  /// Where the loop of the chosen track is, on this device's time. Null
  /// without one, and for an input.
  final LoopAnchor? loop,

  /// The loudest points of that loop. Null while there is no picture of it.
  final Uint8List? picture,

  /// The pedals and the sounds to choose from. Null until the console says
  /// them.
  final ShelfInfo? shelf,

  /// Which tracks play alone. Null until the console says it.
  final ListenInfo? listen,
}) extends Equatable {
  /// The chosen input, or null when a track is chosen.
  InputInfo? get input => switch (spot) {
    BoardPlace(stage: BoardStage.input, :final index) => inputs[index],
    _ => null,
  };

  /// The chosen track, or null when an input is chosen.
  TrackInfo? get track => switch (spot) {
    BoardPlace(stage: BoardStage.track, :final index) => tracks[index],
    _ => null,
  };

  /// Whether the chosen track plays alone. Null for an input, and for a console
  /// that did not say.
  bool? get isSolo => switch (spot) {
    BoardPlace(stage: BoardStage.track, :final index) =>
      listen?.tracks.elementAtOrNull(index)?.solo,
    _ => null,
  };

  /// Whether the track at [channel] is silent because others play alone.
  bool isSilenced(int channel) => listen?.silences(channel) ?? false;

  /// How the chosen one is called, or null when nothing is chosen.
  String? get name => input?.name ?? track?.name;

  /// Its level, a linear gain.
  double? get gain => input?.gain ?? track?.gain;

  /// Where it is, from -1 (left) to 1 (right).
  double? get pan => input?.pan ?? track?.pan;

  /// The cable that shows, of a track that several inputs record to.
  BoardCable get cable => BoardCable(board: board, picked: pickedInput);

  /// The input at the start of the cable that shows, or null when it starts
  /// with what the track recorded.
  int? get shownInput => switch (spot) {
    BoardPlace(stage: BoardStage.input, :final index) => index,
    _ => cable.input,
  };

  /// How [pedal] stands, or null until the console says it.
  PedalSettings? settingsOf(PedalInfo pedal) => knobs?.pedals[pedal.slot];

  /// The names of the other inputs whose cables join the one that shows.
  List<String> get joining => [
    for (final input in cable.inputs)
      if (input != shownInput) ?inputs[input]?.name,
  ];

  /// The pedal [slot] as the board has it now, on whichever cable, or null when
  /// it is not there.
  PedalInfo? pedalIn(String slot) => [
    for (final run in board?.runs ?? const <BoardRun>[])
      for (final pedal in run.pedals)
        if (pedal.slot == slot) pedal,
  ].firstOrNull;

  /// Whether this board has pedals, and none is on.
  bool get areEffectsOff {
    final all = knobs?.pedals.values ?? const <PedalSettings>[];
    return all.isNotEmpty && all.every((pedal) => !pedal.on);
  }

  /// The first track that [input] records to, whose colour it has.
  int? firstTrackOf(int input) {
    for (final MapEntry(key: channel, value: track) in tracks.entries) {
      if (track.inputs.contains(input)) return channel;
    }
    return null;
  }

  @override
  List<Object?> get props => [
    inputs,
    tracks,
    session,
    spot,
    board,
    knobs,
    pickedInput,
    isPlaying,
    loop,
    picture,
    shelf,
    listen,
  ];
}
