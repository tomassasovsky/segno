part of 'link_cubit.dart';

/// The link to the console, for every page.
class const LinkState({
  /// Whether this device's consoles were read, so that none means none.
  final bool isReady = false,
  final ConsoleState console = const ConsoleState(),

  /// Whether there are values of the console to show, new or old.
  final bool hasValues = false,

  /// Whether the console is on and its sound is not.
  final bool isSilent = false,

  /// The last thing the console did not do.
  final LinkRefusal? refusal,
}) extends Equatable {
  /// Whether it is the console that this app plays itself.
  bool get isPretend => console.console?.address == ConsoleAddress.pretend;

  /// What a page that needs the console can show.
  LinkFace get face => switch (console.link) {
    _ when !isReady => LinkFace.starting,
    ConsoleLinkStatus.online => LinkFace.live,
    ConsoleLinkStatus.quiet => LinkFace.waiting,
    ConsoleLinkStatus.connecting =>
      hasValues ? LinkFace.waiting : LinkFace.connecting,
    ConsoleLinkStatus.none ||
    ConsoleLinkStatus.searching ||
    ConsoleLinkStatus.lost ||
    ConsoleLinkStatus.refused => LinkFace.off,
  };

  LinkState _with({
    bool? isReady,
    ConsoleState? console,
    bool? hasValues,
    bool? isSilent,
    LinkRefusal? refusal,
  }) => LinkState(
    isReady: isReady ?? this.isReady,
    console: console ?? this.console,
    hasValues: hasValues ?? this.hasValues,
    isSilent: isSilent ?? this.isSilent,
    refusal: refusal ?? this.refusal,
  );

  @override
  List<Object?> get props => [isReady, console, hasValues, isSilent, refusal];
}

/// What a page that needs the console can show.
enum LinkFace {
  /// The app has just opened. It is not known yet.
  starting,

  /// The first link opens. There is nothing to show yet.
  connecting,

  /// The console as it is now.
  live,

  /// The console as it was a moment ago. Nothing can be sent.
  waiting,

  /// No console.
  off,
}

/// Something that the player asked for and the console did not do.
class const LinkRefusal({
  /// Counts them: the same one twice is said twice.
  required final int number,
  required final CommandReason reason,

  /// Whether the console was there to say so.
  required final bool wasOnline,
}) extends Equatable {
  @override
  List<Object?> get props => [number, reason, wasOnline];
}
