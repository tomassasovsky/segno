# companion_protocol

What a Segno console and the companion app say to each other. Pure Dart, used by
both sides: `companion_server_client` and `companion_repository` on the console,
the app's link client and its repositories under `apps/companion`.

- `ClientMessage` and `ServerMessage`, the frames of the WebSocket.
- `Command`, what the player asks for, and `CommandAnswer`, what the console says
  to it.
- `StateValue`, what each key of the console's state holds. `StateKeys` has the
  keys, `BoardPlace` the names of the places pedals are in, and `PlaySource` those
  of what plays in the outputs.
- The bodies of the HTTP routes: `HelloReply`, `PairStartAsk`, `PairStarted`,
  `PairFinishAsk`, `PairFinished`, `TakeFilesReply`, `TakePedalsReply`,
  `PedalsAsk`, `TakeBoard`, `RemadeReply` and `RouteRefusal`.
- `CompanionCodec`, their JSON.
- `ClockSync` and `LoopAnchor`, to draw a playhead of the console on another
  clock.

The routes, the order of the messages and the rules around them are in
[the plan](../../docs/plan/2026-12-26-feat-companion-app-plan.md), "Protocol,
version 1". Those for the pedals of a take are:

- `GET /takes/<id>/pedals?language=es` answers a `TakePedalsReply`, and
  `POST /takes/<id>/pedals/<track>?language=es` takes a `PedalsAsk` and answers a
  `TakeBoard`. A `<track>` is a `BoardPlace.text`.
- `GET /takes/<id>/remade/<track>/<name>` answers a `RemadeReply`. While the
  console records a take it refuses with `takeRunning`.
- `GET /takes/<id>/remade/<track>/<name>/<piece>` answers the frames of piece
  `<piece>`, from 0, of `kRemadePieceSeconds` each: left and right as 32-bit
  floats, little-endian, without a header. A piece that is not ready is
  `notFound`.

[The plan for them](../../docs/plan/2026-12-30-feat-pedals-in-edit-plan.md) says
why.

## Reading

A frame that is not the protocol throws a `CompanionFormatException`, and nothing
else, whatever the other side sent. The exception names the field, never its
content, which can be a proof or a token.

- Fields nobody knows are ignored, and so are unknown keys of the state.
- An unknown message of the console reads as null. An unknown command reads as an
  `UnknownCommand`, so that the console can answer `unsupported`.
- Ranges are not checked here. The console answers a gain of 9 with `invalid`.

## Changing it

A field may be added within a version. A field never changes its meaning within
one, and an enum gets no new value: the other side would refuse it. For those,
raise `kCompanionProtocolVersion`. The fields of `ClientHello`, `ServerBye` and
`HelloReply` stay the same in every version, so that two versions can still tell
each other apart.

`test/fixtures/v2` has one file for each message, command, state value and body.
Both sides test against these files.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
