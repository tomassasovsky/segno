part of 'words_cubit.dart';

/// The words, where they are, and what they go with.
class const WordsState({
  /// The time that [place] is on. It is asked in each frame.
  required final ConsoleClock clock,

  /// Whether the songs were read, so that none means none.
  final bool isReady = false,

  /// Null when there is none.
  final Song? song,

  /// The song after it in the set.
  final Song? nextSong,
  final WordsPlace place = const WordsPlace(),
  final ConsoleLinkStatus link = ConsoleLinkStatus.none,

  /// Whether the loops of the console have bars to count.
  final bool hasBars = false,

  /// Whether the loops run, as far as this device knows.
  final bool isCounting = false,

  /// Whether the music plays, as the console said last.
  final bool isPlaying = false,

  /// Whether the console can start the loops.
  final bool canPlay = false,

  /// The tracks of the console, by their channel.
  final Map<int, TrackInfo> tracks = const {},

  /// How large the player wants the words. 1 is the size of the design.
  final double size = 1,
}) extends Equatable {
  static const double minSize = .64;
  static const double maxSize = 1.6;
  static const double sizeStep = .12;

  /// Whether the console answers, or did a moment ago.
  bool get _isThere => switch (link) {
    ConsoleLinkStatus.online ||
    ConsoleLinkStatus.quiet ||
    ConsoleLinkStatus.connecting => true,
    _ => false,
  };

  /// Whether there is nothing to go with, so that only the player moves the
  /// words.
  bool get isByHand => !isCounting && !(hasBars && _isThere);

  /// Whether there are loops to start the words with, or to go with at once.
  bool get canStart => !isByHand && (isCounting || isPlaying || canPlay);

  /// What the player should know about the console, the most important first.
  List<WordsNotice> get notices => [
    if (!_isThere) WordsNotice.off,
    if (place.isOn && isCounting && link != ConsoleLinkStatus.online)
      WordsNotice.runsOn,
    if (_isThere && isByHand) WordsNotice.noBars,
  ];

  /// The part that shows. Only with a [song].
  SongPart get part => song!.parts[place.part];

  bool get isLastPart => song == null || place.part == song!.parts.length - 1;

  /// The part that comes next, or null after the last one.
  SongPart? get nextPart => switch (place.goingTo) {
    final to? => song!.parts[to],
    null => isLastPart ? null : song!.parts[place.part + 1],
  };

  /// Whether the player has to act within a bar.
  bool get isSoon =>
      place.span != null &&
      place.barsLeft == 1 &&
      (!place.isStaying || place.goingTo != null);

  /// Whether the song says which tracks play when. Without that, everything
  /// that plays would seem to have to stop.
  bool get hasTracks => song!.parts.any((part) => part.tracks.isNotEmpty);

  /// The tracks that [nextPart] has and that do not sound now.
  List<int> get comingIn =>
      [...?nextPart?.tracks.where((track) => !_sounds(track))]..sort();

  /// The tracks that sound now and that [nextPart] does not have.
  List<int> get goingOut {
    final next = nextPart;
    if (next == null) return const [];
    return [
      ...{
        ...tracks.keys,
        ...part.tracks,
      }.difference(next.tracks).where(_sounds),
    ]..sort();
  }

  /// What the feet did counts, and not what the part says. Without music, or
  /// without news of it, the part is all there is to go by.
  bool _sounds(int channel) {
    if (link != ConsoleLinkStatus.online || !isPlaying) {
      return part.tracks.contains(channel);
    }
    final track = tracks[channel];
    return track != null &&
        !track.muted &&
        switch (track.state) {
          TrackState.recording ||
          TrackState.overdubbing ||
          TrackState.playing => true,
          TrackState.empty || TrackState.stopped => false,
        };
  }

  WordsState _sized(double size) => WordsState(
    clock: clock,
    isReady: isReady,
    song: song,
    nextSong: nextSong,
    place: place,
    link: link,
    hasBars: hasBars,
    isCounting: isCounting,
    isPlaying: isPlaying,
    canPlay: canPlay,
    tracks: tracks,
    size: size,
  );

  @override
  List<Object?> get props => [
    clock,
    isReady,
    song,
    nextSong,
    place,
    link,
    hasBars,
    isCounting,
    isPlaying,
    canPlay,
    tracks,
    size,
  ];
}

/// What the player should know about the console.
enum WordsNotice {
  /// No console answers.
  off,

  /// The words go on by themselves, from what the console said last.
  runsOn,

  /// The console answers, and has no bars to go with.
  noBars,
}
