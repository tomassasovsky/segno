part of 'sounds_cubit.dart';

/// Everything with a board, and the board of the one that is chosen.
class const SoundsState({
  /// The inputs, by their ids and in the order of the console.
  final Map<int, InputInfo> inputs = const {},

  /// The tracks, by their channels.
  final Map<int, TrackInfo> tracks = const {},

  /// The outputs, by their ids and in the order of the console.
  final Map<int, BoardOutput> outputs = const {},

  /// The boards that several sources run through. Null for a console that
  /// does not open them from here.
  final SharedBoardsInfo? shared,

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
  /// without one, and for anything else.
  final LoopAnchor? loop,

  /// The loudest points of that loop. Null while there is no picture of it.
  final Uint8List? picture,

  /// The pedals and the sounds to choose from. Null until the console says
  /// them.
  final ShelfInfo? shelf,

  /// Which tracks play alone. Null until the console says it.
  final ListenInfo? listen,

  /// For each pedal that was swapped while this board shows, the slot of the
  /// one that took its place.
  final Map<String, String> swapped = const {},

  /// What was done last, until the player changes something else.
  final SoundsDone? done,
}) extends Equatable {
  /// Everything with a board, in the order of the strip.
  List<BoardPlace> get spots => [
    for (final id in inputs.keys) BoardPlace.input(id),
    for (final channel in tracks.keys) BoardPlace.track(channel),
    for (final spot in [
      const BoardPlace.allTracks(),
      for (final id in outputs.keys) BoardPlace.output(id),
    ])
      if (shared?.looks.containsKey(spot.text) ?? false) spot,
  ];

  /// The chosen input, or null when something else is chosen.
  InputInfo? get input => switch (spot) {
    BoardPlace(stage: BoardStage.input, :final index) => inputs[index],
    _ => null,
  };

  /// The chosen track, or null when something else is chosen.
  TrackInfo? get track => switch (spot) {
    BoardPlace(stage: BoardStage.track, :final index) => tracks[index],
    _ => null,
  };

  /// The chosen output, or null when something else is chosen.
  BoardOutput? get output => switch (spot) {
    BoardPlace(stage: BoardStage.output, :final index) => outputs[index],
    _ => null,
  };

  /// Whether the chosen track plays alone. Null for anything else, and for a
  /// console that did not say.
  bool? get isSolo => switch (spot) {
    BoardPlace(stage: BoardStage.track, :final index) =>
      listen?.tracks.elementAtOrNull(index)?.solo,
    _ => null,
  };

  /// Whether the track at [channel] is silent because others play alone.
  bool isSilenced(int channel) => listen?.silences(channel) ?? false;

  /// The saved sound called [name], however it is written, or null. The one
  /// with the id [except] does not count.
  SoundInfo? savedAs(String name, {String? except}) => shelf?.saved
      .where(
        (sound) =>
            sound.id != except &&
            sound.name.toLowerCase() == name.toLowerCase(),
      )
      .firstOrNull;

  /// What the player calls the chosen one. Null for all tracks, which have no
  /// name of their own, and when nothing is chosen.
  String? get name => input?.name ?? track?.name ?? output?.name;

  /// Its level, a linear gain. All tracks have none.
  double? get gain => input?.gain ?? track?.gain ?? output?.mix.gain;

  /// Where it is, from -1 (left) to 1 (right). All tracks have none.
  double? get pan => input?.pan ?? track?.pan ?? output?.mix.pan;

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

  /// The pedal [slot] as the board has it now, on whichever cable, or the one
  /// that took its place. Null when there is neither.
  PedalInfo? pedalIn(String slot) {
    final pedals = {for (final pedal in board.pedals) pedal.slot: pedal};
    String? now = slot;
    while (now != null && !pedals.containsKey(now)) {
      now = swapped[now];
    }
    return pedals[now];
  }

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
    outputs,
    shared,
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
    swapped,
    done,
  ];
}

/// An output with a board.
class const BoardOutput({
  required final String name,
  required final OutputMixInfo mix,
}) extends Equatable {
  @override
  List<Object?> get props => [name, mix];
}

extension on BoardInfo? {
  /// Its pedals, on whichever cable.
  Iterable<PedalInfo> get pedals =>
      this?.runs.expand((run) => run.pedals) ?? const [];
}

/// Something that was done on the page. Each time it is another one, also when
/// the same is done again.
sealed class const SoundsDone({
  /// Whether the console can take it back.
  required final bool canUndo,
});

/// A copy of [pedal], which is its name, is at the end of the board of [to].
final class const PedalCopied({
  required final String pedal,
  required final BoardPlace to,
  required super.canUndo,
}) extends SoundsDone;

/// Every control of a pedal is back to how it comes.
final class const PedalReset({required super.canUndo}) extends SoundsDone;

/// The sound of the board is saved as [name].
final class const SoundSaved({
  required final String name,
  required super.canUndo,
}) extends SoundsDone;

/// The saved sound [name] is deleted.
final class const SoundDeleted({
  required final String name,
  required super.canUndo,
}) extends SoundsDone;
