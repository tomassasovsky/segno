---
description: Where a Cubit or Bloc is constructed and who closes it
paths:
  - "**/*.dart"
  - "**/pubspec.yaml"
---

# Cubit ownership

Create a cubit in `BlocProvider(create:)`. A cubit that lives for the whole process is constructed in `AppRuntime` or `_AppState`, passed with `BlocProvider.value`, and `close()`d in that state's `dispose`.

Split a cubit only when it has two reasons to change. Length is not a reason. `ControlCubit`, `SessionCubit`, `AudioSetupCubit`, `PerformanceRecorderCubit`, `LooperBloc`, `MonitorCubit`, `FxCubit`, `WifiCubit`, `LibraryAudioCubit`, `LibraryCubit`, `UpdateCubit`, and `TouchCalibrationCubit` each have one job. A rule a view or a pure function already owns stays there. A widget test of it is not a reason to move it into a cubit. `visibleWifiNetworks`, `wifiSignalBars`, `idleKeepsAwake`, the network sheet's 8-character floor, and the standing notices are that. The FX page asks before it calls `FxPresetsCubit.save` with `replacing`; without it, `save` and `rename` refuse a taken name. The Loop mode page asks in its panel and then calls `RecordOptionsCubit.resolveLooperMode`. The question stays in the view. A test provides a repository to the cubit that takes it. `LooperPage`, `TracksView`, and `PedalSetupPage` do not read the repositories their harnesses still provide.

A public cubit method returns `void`, `Future<void>` or `FutureOr<void>`. `bloc lint` refuses anything else and `dart analyze` does not, so in a worktree under `.claude/` only CI reports it.

A `Widget` or `State` field does not call a cubit or bloc constructor. A field initializer on a `Widget` runs again whenever the widget is constructed, leaks the instance, and resets its state. A process-lifetime cubit is assigned in `initState`.

A `State` may cache `context.read<SomeCubit>()` in a `late final` so `dispose` can call `stopWatching`, `discardDraft`, or `endDeviceScan` after `context` is unsafe. That field does not call `close()`.

```dart
// Wrong. One cubit per widget construction, never closed.
class FooView extends StatelessWidget {
  final cubit = FooCubit();
}

// Right. The page owns the cubit.
BlocProvider(
  create: (context) => FooCubit(
    repository: context.read<FooRepository>(),
  ),
  child: const FooView(),
)
```
