# Segno companion

The app for tablets and phones (Android and iOS) that controls a Segno console
over the local network. [docs/COMPANION.md](../../docs/COMPANION.md) says how to
install it, pair it with a console and build it, how the code is laid out, and
what this version cannot do. The plan is in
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

The words are in `lib/l10n/arb/`, in English and Spanish. After a change there,
run `flutter gen-l10n`.

The app's own packages go in `packages/`. Each has tests and a `coverage_floor`
file with the coverage they must reach, in percent.
`tool/run_companion_tests.sh` at the repository root runs them.

Nothing here may depend on `segno_engine`: it builds for the console and for
macOS only.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE). The typefaces are under the SIL Open
Font Licence. The app shows the licence of each: tap the connection, then the
button at the foot of the card.
