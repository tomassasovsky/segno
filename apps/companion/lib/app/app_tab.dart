import 'package:companion_protocol/companion_protocol.dart';

/// The tabs, in the order of the router's branches.
enum AppTab {
  mix(CompanionPage.mix, needsConsole: true),
  sounds(CompanionPage.sounds, needsConsole: true),
  beat(CompanionPage.beat, needsConsole: true),

  /// The console sends nothing more for it.
  loop(CompanionPage.none, needsConsole: true),

  /// Played with too. It goes on without a console: the words are here.
  words(CompanionPage.words),
  songs(CompanionPage.songs),
  takes(CompanionPage.takes);

  new(this.page, {this.needsConsole = false});

  /// What the console calls it.
  final CompanionPage page;

  /// Whether it shows nothing without a console.
  final bool needsConsole;

  /// Whether it is open while the player's hands are on an instrument.
  bool get isPlaying => needsConsole || this == words;
}
