# console_link_client

Data client for a Segno console on the network.

- `ConsoleLinkClient` asks who a console is, pairs, opens the link and reads the
  files of a take. Each failure is a `LinkException`.
- `ConsoleLink` is the open WebSocket.
- `SocketConsoleLinkClient` talks to a real console, `PretendConsoleLinkClient`
  plays one on this device, and `RoutingConsoleLinkClient` chooses by the
  address. The first two reach nothing yet.
- `writePretendTake` writes a whole take, the same one each time.

`package:console_link_client/testing.dart` has a client whose console, and a link
whose other end, the test plays.

## Testing

```sh
dart test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
