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

Pairing keeps strangers' apps out. It is not security: the link is plain text.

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
