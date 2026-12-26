# console_repository

Repository for the console the app controls.

- `ConsoleRepository` finds it, pairs, keeps the link and mirrors its state.
- `ConsoleState` is how the link is.
- `ConsoleClock` says where the loops are now.
- `ControlHold` is a finger on a control.

Its values and commands are those of `companion_protocol`. The app calls `load()`
once, at its start: it links with the console it used last.

## Inside

- `ConsoleRepository` has the link's life: whom to ask, when to try again, when
  to stop.
- `KnownConsoles` keeps the paired consoles and their tokens on the device.
- `ConsoleMirror` has the console's values, and over them those of the fingers.
- `ConsoleCommands` sends commands, holds and steps to undo.
- `LinkClock` measures the console's time and puts the loops on this device's.

The app asks a console who it is before it says the token: every console is
`segno.local`, and an address can become another one's.

## Testing

```sh
flutter test
```

The tests run in fake time against `test/helpers/scripted_console.dart`. They may
use the console's own packages too, to put both ends of the link together.

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
