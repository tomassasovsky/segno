# companion_server_client

Data client for the server that phones and tablets connect to. It speaks the HTTP
routes and the WebSocket of [`companion_protocol`](../companion_protocol) and
holds no rule: `CompanionRequests`, which `companion_repository` implements,
decides who may connect and what may be read.

- `CompanionServerClient.bind` opens a `CompanionServer`.
- `CompanionConnection` is the link of one device.
- `ServedTake` lists the files of a take that a device may download. A request
  reaches these and nothing else: the app runs as root, so no name of a request
  ever becomes a path, and no link in a take is followed.
- `RemadePiece` says where the console has the piece of a remade sound. The name
  of a sound can have letters, digits, `_` and `-` only; another one is not
  found, and the console never hears it.

`HttpCompanionServerClient` serves over `dart:io` on the isolate that binds it.

- It speaks TLS 1.3 only, with the certificate and the key that `bind` is given.
- A request that breaks, stalls or is not HTTP ends its own connection and
  nothing else. Its `log` gets the type of an error, never its text, which can
  hold a proof or a token.
- It asks the console for the next message only when the device's socket takes
  it. A device that takes nothing or says nothing for 6 s is cut.
- Files leave at `kDownloadBytesPerSecond`, all devices together, because one
  thread that streams memory at full speed slows the console's audio callback.
  Measured on a console with `tool/link_load.dart`, plain and encrypted, while
  loops played: with the even sending below, no dropouts at this speed
  (31 December 2026, SEG-324).
- On Linux the system sends evenly on each connection, no faster than that. A
  slow device otherwise gets the waiting data in bursts, and with those the
  audio thread wakes late.
- One device has one download, and beside it one piece of a remade sound. The
  newest of each ends the one before.
- `GuardedServerSocket` limits the open connections, per address and in all, and
  ends the ones above that. Without it a device that is not paired could use up
  the files the console's app may have open. It encrypts each connection before
  the server hears of it, and ends a handshake that takes longer than 2.5 s.
- [`RawSocketAdapter`](../raw_socket_adapter) gives the HTTP server each
  connection as a `Socket`. The server accepts `RawSocket`s itself, because only
  those can be ended in the middle of a TLS handshake (SEG-324).
- `StrangerRate` limits what devices that are not paired cost the console each
  second: the handshakes from an address that no paired device has used, and the
  requests without a paired device's token. It drops the others without an
  answer.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
