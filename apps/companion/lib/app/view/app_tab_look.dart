import 'package:companion/app/app_tab.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';

/// What a tab is on the screen.
extension AppTabLook on AppTab {
  CompanionIcons get icon => switch (this) {
    AppTab.mix => CompanionIcons.mix,
    AppTab.sounds => CompanionIcons.sounds,
    AppTab.beat => CompanionIcons.beat,
    AppTab.loop => CompanionIcons.loops,
    AppTab.words => CompanionIcons.words,
    AppTab.songs => CompanionIcons.songs,
    AppTab.takes => CompanionIcons.takes,
  };

  String label(AppLocalizations l10n) => switch (this) {
    AppTab.mix => l10n.tabMix,
    AppTab.sounds => l10n.tabSounds,
    AppTab.beat => l10n.tabBeat,
    AppTab.loop => l10n.tabLoop,
    AppTab.words => l10n.tabWords,
    AppTab.songs => l10n.tabSongs,
    AppTab.takes => l10n.tabTakes,
  };
}
