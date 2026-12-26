import 'dart:async';

import 'package:companion/app/app_tab.dart';
import 'package:companion/app/cubit/tabs_cubit.dart';
import 'package:companion/app/view/app_tab_look.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:songs_repository/songs_repository.dart';

/// The tabs, and the page of the open one.
class const AppShell({
  required final StatefulNavigationShell navigationShell,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) {
      final tabs = TabsCubit(
        console: context.read<ConsoleRepository>(),
        songs: context.read<SongsRepository>(),
        screen: context.read<ScreenRepository>(),
      );
      unawaited(tabs.start());
      return tabs;
    },
    // It starts at once: the first page waits for it.
    lazy: false,
    child: AppShellView(navigationShell: navigationShell),
  );
}

class const AppShellView({
  required final StatefulNavigationShell navigationShell,
  super.key,
}) extends StatefulWidget {
  @override
  State<AppShellView> createState() => _AppShellViewState();
}

class _AppShellViewState extends State<AppShellView> {
  @override
  void didUpdateWidget(AppShellView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A page leads to another tab too, not only the tabs do.
    final current = widget.navigationShell.currentIndex;
    if (current != oldWidget.navigationShell.currentIndex) {
      unawaited(context.read<TabsCubit>().opened(AppTab.values[current]));
    }
  }

  void _onTabs(BuildContext context, TabsState state) {
    final tab = state.tab;
    if (tab != null && tab.index != widget.navigationShell.currentIndex) {
      widget.navigationShell.goBranch(tab.index);
    }
  }

  void _onTrouble(BuildContext context, TabsState state) {
    final l10n = context.l10n;
    CompanionToasts.of(context).show(switch (state.trouble!) {
      SongsUnread() => l10n.connectSongsUnread,
      SongsUnkept() => l10n.connectSongsUnkept,
    });
  }

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final l10n = context.l10n;
    final navigationShell = widget.navigationShell;
    final current = navigationShell.currentIndex;
    final tab = AppTab.values[current];
    final tabs = [
      for (final tab in AppTab.values) (icon: tab.icon, label: tab.label(l10n)),
    ];
    // The tab you are on leads back to its first page.
    void open(int index) =>
        navigationShell.goBranch(index, initialLocation: index == current);
    final page = LinkCover(
      needsConsole: tab.needsConsole,
      isPlaying: tab.isPlaying,
      child: navigationShell,
    );
    return MultiBlocListener(
      listeners: [
        BlocListener<TabsCubit, TabsState>(
          listenWhen: (before, now) => before.tab != now.tab,
          listener: _onTabs,
        ),
        BlocListener<TabsCubit, TabsState>(
          listenWhen: (before, now) =>
              before.trouble != now.trouble && now.trouble != null,
          listener: _onTrouble,
        ),
      ],
      child: Scaffold(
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
                  trailing: const LinkStatus(),
                ),
              // The page keeps its place in the tree at every width, or a turn
              // of the screen would start it over.
              Expanded(
                child: PretendFrame(isShown: !wide, child: page),
              ),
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
      ),
    );
  }
}
