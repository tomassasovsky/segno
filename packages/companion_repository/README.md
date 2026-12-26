# companion_repository

Repository for the phones and tablets that control the console.

- `CompanionRepository` pairs them and runs the session of each connected one.
  It is an interface so far.
- `CompanionState` is what the console's page shows.
- `CompanionConsole` is the console as they see it. The app implements it over
  the looper and its settings.
- `CompanionDeviceStore` keeps the paired devices. The app implements it over its
  settings, because a repository imports no other one.

`package:companion_repository/system.dart` has the server for the composition
root.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
