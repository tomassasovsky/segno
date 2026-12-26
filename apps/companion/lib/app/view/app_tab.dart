import 'package:companion/l10n/l10n.dart';

/// The tabs, in the order of the router's branches.
enum AppTab {
  mix,
  sounds,
  beat,
  words,
  songs,
  takes;

  String label(AppLocalizations l10n) => switch (this) {
    mix => l10n.tabMix,
    sounds => l10n.tabSounds,
    beat => l10n.tabBeat,
    words => l10n.tabWords,
    songs => l10n.tabSongs,
    takes => l10n.tabTakes,
  };
}
