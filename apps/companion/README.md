# Segno companion

The app for tablets and phones (Android and iOS) that controls a Segno console
over the local network. The plan is in
`docs/plan/2026-12-26-feat-companion-app-plan.md`.

```sh
flutter pub get
flutter run --flavor development -t lib/main_development.dart
```

The flavors are `development` and `production`. They install side by side.

After a change to `lib/app/router/routes.dart`, write its generated half again:

```sh
dart run build_runner build
```

CI's `companion-apk` artifact is the production flavor, signed with the
[public test key](android/public-test-key/README.md).

The app's own packages go in `packages/`. Each has tests and a `coverage_floor`
file with the coverage they must reach, in percent.
`tool/run_companion_tests.sh` at the repository root runs them.

Nothing here may depend on `segno_engine`: it builds for the console and for
macOS only.
