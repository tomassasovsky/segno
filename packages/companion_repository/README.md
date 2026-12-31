# companion_repository

Repository for the phones and tablets that control the console.

- `CompanionRepository` pairs them and runs the session of each connected one:
  the whole state once, then what changed, the answers to its commands, the
  levels, the playheads and the pictures of the loops. Nothing is sent while
  nothing changes. The server starts when the player turned it on and the app
  gave it a console with `attach`.
- `CompanionState` is what the console's page shows.
- `CompanionConsole` is the console as they see it. The app implements it over
  the looper and its settings.
- `CompanionDeviceStore` keeps the paired devices and the console's certificate.
  The app implements it over its settings, because a repository imports no other
  one.

The console makes its certificate when the server starts for the first time. Its
fingerprint is the console's id, so a new certificate is a new console.

A device pairs with the six digits on the console's page, and nobody sends them.
Both sides run an exchange (SPAKE2, in `pairing_crypto`) that also covers the
certificate each one sees. A machine in between gets neither the digits nor a
token, and one guess in a million for each try. An exchange lasts 30 seconds.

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
