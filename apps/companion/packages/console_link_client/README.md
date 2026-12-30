# console_link_client

Data client for a Segno console on the network.

- `ConsoleLinkClient` asks who a console is, pairs, opens the link and reads the
  files of a take. Each failure is a `LinkException`.
- `ConsoleLink` is the open WebSocket.
- `SocketConsoleLinkClient` talks to a real console, `PretendConsoleLinkClient`
  plays one on this device, and `RoutingConsoleLinkClient` chooses by the
  address.
- A download goes on from what an earlier one left in `<file>.part`, and starts
  again when the console has another version of the file.
- `writePretendTake` writes a whole take, the same one each time.

The pretend console does what every command asks, in the order the real one
says things, and remembers it from one link to the next. It has the sessions,
the tracks and the pedals of the approved drawing, one session without loops and
three takes. A test makes it slow with `delay`, still with `silent`, lets it
refuse with `refusal` and `answer`, ends its link with `endLink`, and lets
somebody at the console do something with `act`. It makes its takes on another
isolate, so a widget test asks for them inside `runAsync`.

`package:console_link_client/testing.dart` has a client whose console, and a link
whose other end, the test plays.

## Testing

```sh
dart test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
