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

  /// How the chosen one is called, or null when nothing is chosen.
  String? get name => input?.name ?? track?.name;

  /// Its level, a linear gain.
  double? get gain => input?.gain ?? track?.gain;

  /// Where it is, from -1 (left) to 1 (right).
  double? get pan => input?.pan ?? track?.pan;

  /// The inputs that each have a cable on this board. Empty when it has one
  /// cable from end to end.
  List<int> get runInputs => switch (board) {
    BoardInfo(:final runs) when runs.length > 1 => [
      for (final run in runs) ?run.input,
    ],
    _ => const [],
  };

  /// The input at the start of the cable that shows, or null when it starts
  /// with what the track recorded.
  int? get shownInput => switch (spot) {
    BoardPlace(stage: BoardStage.input, :final index) => index,
    _ when runInputs.contains(pickedInput) => pickedInput,
    _ => runInputs.firstOrNull,
  };

  /// The pedals on the cable that shows: those of its input, then those that
  /// all share.
  List<PedalInfo> get pedals => [
    for (final run in board?.runs ?? const <BoardRun>[])
      if (runInputs.isEmpty || run.input == null || run.input == shownInput)
        ...run.pedals,
  ];

  /// The pedal where the cables of the other inputs come together with the one
  /// that shows, or null when they do at the speaker.
  PedalInfo? get joinedPedal => [
    for (final run in board?.runs ?? const <BoardRun>[])
      if (run.input == null) ...run.pedals,
  ].firstOrNull;

  /// What puts [pedal] on the cable that shows so that [to] of its other pedals
  /// stand before it, or null when it is there already or gone.
  ///
  /// The cable can run through several chains. As on the console, a pedal stays
  /// in its own while it is beside another one of it.
  MovePedal? moveOf(PedalInfo pedal, int to) {
    final others = [...pedals];
    final from = others.indexWhere((other) => other.slot == pedal.slot);
    if (from < 0 || from == to) return null;
    final chain = others.removeAt(from).chain;
    final before = to > 0 ? others[to - 1].chain : null;
    final after = to < others.length ? others[to].chain : null;
    final home = before == chain || after == chain
        ? chain
        : after ?? board!.runs.last.chains.last;
    return MovePedal(
      chain: chain,
      slot: pedal.slot,
      to: home,
      index: others.take(to).where((other) => other.chain == home).length,
    );
  }

  /// How [pedal] stands, or null until the console says it.
  PedalSettings? settingsOf(PedalInfo pedal) => knobs?.pedals[pedal.slot];

  /// The names of the other inputs whose cables join the one that shows.
  List<String> get joining => [
    for (final input in runInputs)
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
  ];
}
