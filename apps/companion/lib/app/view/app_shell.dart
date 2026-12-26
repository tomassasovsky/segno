import 'package:companion/app/view/app_tab.dart';
import 'package:companion/app/view/app_tabs.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// From this width on the tabs are a row at the top and pages show two things
/// side by side. Below it the tabs are a bar at the bottom.
const double kWideWidth = 860;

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
