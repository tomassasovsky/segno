import 'package:companion/app/view/app_tab.dart';
import 'package:companion/app/view/app_tabs.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class const AppShell({
  required final StatefulNavigationShell navigationShell,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= kWideWidth;
    final current = navigationShell.currentIndex;
    // The tab you are on leads back to its first page.
    void open(AppTab tab) => navigationShell.goBranch(
      tab.index,
      initialLocation: tab.index == current,
    );
    return Scaffold(
      body: SafeArea(
        bottom: wide,
        child: Column(
          children: [
            if (wide) TopTabs(current: AppTab.values[current], onOpen: open),
            Expanded(child: navigationShell),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : BottomTabs(current: AppTab.values[current], onOpen: open),
    );
  }
}
