// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'routes.dart';

// **************************************************************************
// GoRouterGenerator
// **************************************************************************

List<RouteBase> get $appRoutes => [$tabsRoute, $connectRoute];

RouteBase get $tabsRoute => StatefulShellRouteData.$route(
  factory: $TabsRouteExtension._fromState,
  branches: [
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/mix',
          hasOverriddenOnExit: false,
          factory: $MixRoute._fromState,
        ),
      ],
    ),
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/sounds',
          hasOverriddenOnExit: false,
          factory: $SoundsRoute._fromState,
        ),
      ],
    ),
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/beat',
          hasOverriddenOnExit: false,
          factory: $BeatRoute._fromState,
        ),
      ],
    ),
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/loop',
          hasOverriddenOnExit: false,
          factory: $LoopRoute._fromState,
        ),
      ],
    ),
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/words',
          hasOverriddenOnExit: false,
          factory: $WordsRoute._fromState,
        ),
      ],
    ),
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/songs',
          hasOverriddenOnExit: false,
          factory: $SongsRoute._fromState,
        ),
      ],
    ),
    StatefulShellBranchData.$branch(
      routes: [
        GoRouteData.$route(
          path: '/takes',
          hasOverriddenOnExit: false,
          factory: $TakesRoute._fromState,
          routes: [
            GoRouteData.$route(
              path: ':takeId/edit',
              hasOverriddenOnExit: false,
              parentNavigatorKey: EditRoute.$parentNavigatorKey,
              factory: $EditRoute._fromState,
            ),
          ],
        ),
      ],
    ),
  ],
);

extension $TabsRouteExtension on TabsRoute {
  static TabsRoute _fromState(GoRouterState state) => const TabsRoute();
}

mixin $MixRoute on GoRouteData {
  static MixRoute _fromState(GoRouterState state) => const MixRoute();

  @override
  String get location => GoRouteData.$location('/mix');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $SoundsRoute on GoRouteData {
  static SoundsRoute _fromState(GoRouterState state) => const SoundsRoute();

  @override
  String get location => GoRouteData.$location('/sounds');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $BeatRoute on GoRouteData {
  static BeatRoute _fromState(GoRouterState state) => const BeatRoute();

  @override
  String get location => GoRouteData.$location('/beat');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $LoopRoute on GoRouteData {
  static LoopRoute _fromState(GoRouterState state) => const LoopRoute();

  @override
  String get location => GoRouteData.$location('/loop');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $WordsRoute on GoRouteData {
  static WordsRoute _fromState(GoRouterState state) => const WordsRoute();

  @override
  String get location => GoRouteData.$location('/words');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $SongsRoute on GoRouteData {
  static SongsRoute _fromState(GoRouterState state) => const SongsRoute();

  @override
  String get location => GoRouteData.$location('/songs');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $TakesRoute on GoRouteData {
  static TakesRoute _fromState(GoRouterState state) => const TakesRoute();

  @override
  String get location => GoRouteData.$location('/takes');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

mixin $EditRoute on GoRouteData {
  static EditRoute _fromState(GoRouterState state) =>
      EditRoute(takeId: state.pathParameters['takeId']!);

  EditRoute get _self => this as EditRoute;

  @override
  String get location =>
      GoRouteData.$location('/takes/${Uri.encodeComponent(_self.takeId)}/edit');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}

RouteBase get $connectRoute => GoRouteData.$route(
  path: '/connect',
  hasOverriddenOnExit: false,
  factory: $ConnectRoute._fromState,
);

mixin $ConnectRoute on GoRouteData {
  static ConnectRoute _fromState(GoRouterState state) => const ConnectRoute();

  @override
  String get location => GoRouteData.$location('/connect');

  @override
  void go(BuildContext context) => context.go(location);

  @override
  Future<T?> push<T>(BuildContext context) => context.push<T>(location);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location);

  @override
  void replace(BuildContext context) => context.replace(location);
}
