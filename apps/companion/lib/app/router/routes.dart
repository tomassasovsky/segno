import 'package:companion/app/view/app_shell.dart';
import 'package:companion/beat/beat.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/loop.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/songs/songs.dart';
import 'package:companion/sounds/sounds.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion/words/words.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

part 'routes.g.dart';

/// The navigator above the tabs, for the pages that cover them.
final _rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');

GoRouter createRouter() => GoRouter(
  navigatorKey: _rootNavigatorKey,
  routes: $appRoutes,
  initialLocation: const MixRoute().location,
);

/// The seven tabs. Each keeps its own pages while another one shows. Their
/// order is `AppTab`'s.
@TypedStatefulShellRoute<TabsRoute>(
  branches: [
    TypedStatefulShellBranch<MixBranch>(
      routes: [TypedGoRoute<MixRoute>(path: '/mix')],
    ),
    TypedStatefulShellBranch<SoundsBranch>(
      routes: [TypedGoRoute<SoundsRoute>(path: '/sounds')],
    ),
    TypedStatefulShellBranch<BeatBranch>(
      routes: [TypedGoRoute<BeatRoute>(path: '/beat')],
    ),
    TypedStatefulShellBranch<LoopBranch>(
      routes: [TypedGoRoute<LoopRoute>(path: '/loop')],
    ),
    TypedStatefulShellBranch<WordsBranch>(
      routes: [TypedGoRoute<WordsRoute>(path: '/words')],
    ),
    TypedStatefulShellBranch<SongsBranch>(
      routes: [TypedGoRoute<SongsRoute>(path: '/songs')],
    ),
    TypedStatefulShellBranch<TakesBranch>(
      routes: [
        TypedGoRoute<TakesRoute>(
          path: '/takes',
          routes: [TypedGoRoute<EditRoute>(path: ':takeId/edit')],
        ),
      ],
    ),
  ],
)
class const TabsRoute() extends StatefulShellRouteData {
  @override
  Widget builder(
    BuildContext context,
    GoRouterState state,
    StatefulNavigationShell navigationShell,
  ) => AppShell(navigationShell: navigationShell);
}

class const MixBranch() extends StatefulShellBranchData;

class const SoundsBranch() extends StatefulShellBranchData;

class const BeatBranch() extends StatefulShellBranchData;

class const LoopBranch() extends StatefulShellBranchData;

class const WordsBranch() extends StatefulShellBranchData;

class const SongsBranch() extends StatefulShellBranchData;

class const TakesBranch() extends StatefulShellBranchData;

class const MixRoute() extends GoRouteData with $MixRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const MixPage();
}

class const SoundsRoute() extends GoRouteData with $SoundsRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const SoundsPage();
}

class const BeatRoute() extends GoRouteData with $BeatRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const BeatPage();
}

class const LoopRoute() extends GoRouteData with $LoopRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const LoopPage();
}

class const WordsRoute() extends GoRouteData with $WordsRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const WordsPage();
}

class const SongsRoute() extends GoRouteData with $SongsRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const SongsPage();
}

class const TakesRoute() extends GoRouteData with $TakesRoute {
  @override
  Widget build(BuildContext context, GoRouterState state) => const TakesPage();
}

/// Covers the tabs, which Edit does without. Back leads to the takes.
class const EditRoute({required final String takeId})
    extends GoRouteData
    with $EditRoute {
  static final GlobalKey<NavigatorState> $parentNavigatorKey =
      _rootNavigatorKey;

  @override
  Widget build(BuildContext context, GoRouterState state) =>
      PretendFrame(child: EditPage(takeId: takeId));
}

/// A card over the page it is opened from, so it is pushed, never gone to.
@TypedGoRoute<ConnectRoute>(path: '/connect')
class const ConnectRoute() extends GoRouteData with $ConnectRoute {
  @override
  Page<void> buildPage(BuildContext context, GoRouterState state) =>
      CustomTransitionPage(
        key: state.pageKey,
        opaque: false,
        barrierDismissible: true,
        barrierColor: context.colors.scrim,
        barrierLabel: context.l10n.close,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        transitionsBuilder: (_, _, _, child) => child,
        child: const SafeArea(child: ConnectPage()),
      );
}
