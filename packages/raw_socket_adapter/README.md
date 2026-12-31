# raw_socket_adapter

`RawSocketAdapter` gives the HTTP server and the HTTP client of `dart:io` a
`Socket` over a `RawSocket` (SEG-324).

`dart:io` has no way to end a `SecureSocket` in its TLS handshake: one whose
other side goes silent stays open. Closing the `RawSocket` under a
`RawSecureSocket` ends it, so the console and the companion app do the handshake
on that one, and adapt what comes of it.

It is a support package. `companion_server_client` and `console_link_client` use
it.

## Usage

```dart
final accepted = await server.first;
final giveUp = Timer(limit, accepted.close);
final encrypted = await RawSecureSocket.secureServer(accepted, context);
giveUp.cancel();
final socket = RawSocketAdapter(encrypted, under: accepted);
```

It passes on what those two and a WebSocket use of a `Socket`. Any other member
throws.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
