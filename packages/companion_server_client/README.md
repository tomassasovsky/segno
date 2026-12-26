# companion_server_client

Data client for the server that phones and tablets connect to. It speaks the HTTP
routes and the WebSocket of [`companion_protocol`](../companion_protocol) and
holds no rule: `CompanionRequests`, which `companion_repository` implements,
decides who may connect and what may be read.

- `CompanionServerClient.bind` opens a `CompanionServer`.
- `CompanionConnection` is the link of one device.
- `ServedTake` lists the files of a take that a device may download. A request
  reaches these and nothing else.

`HttpCompanionServerClient` does not open a port yet: `bind` throws a
`CompanionBindException`.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
