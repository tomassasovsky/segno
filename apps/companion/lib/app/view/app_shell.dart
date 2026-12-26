import 'package:companion/app/view/app_tab.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class const AppShell({
  required final StatefulNavigationShell navigationShell,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final l10n = context.l10n;
    final current = navigationShell.currentIndex;
    final tabs = [
      for (final tab in AppTab.values) (icon: tab.icon, label: tab.label(l10n)),
    ];
    // The tab you are on leads back to its first page.
    void open(int index) =>
        navigationShell.goBranch(index, initialLocation: index == current);
    return Scaffold(
      body: SafeArea(
        bottom: wide,
        child: Column(
          children: [
            if (wide)
              CompanionTopTabs(
                label: l10n.tabsLabel,
                tabs: tabs,
                current: current,
                onOpen: open,
              ),
            Expanded(child: navigationShell),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : CompanionBottomTabs(
              label: l10n.tabsLabel,
              tabs: tabs,
              current: current,
              onOpen: open,
            ),
    );
  }
}
