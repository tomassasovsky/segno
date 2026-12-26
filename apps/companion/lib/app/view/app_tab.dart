import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';

/// The tabs, in the order of the router's branches.
enum AppTab {
  mix(CompanionIcons.mix),
  sounds(CompanionIcons.sounds),
  beat(CompanionIcons.beat),
  words(CompanionIcons.words),
  songs(CompanionIcons.songs),
  takes(CompanionIcons.takes);

  new(this.icon);

  final CompanionIcons icon;

  String label(AppLocalizations l10n) => switch (this) {
    mix => l10n.tabMix,
    sounds => l10n.tabSounds,
    beat => l10n.tabBeat,
    words => l10n.tabWords,
    songs => l10n.tabSongs,
    takes => l10n.tabTakes,
  };
}
