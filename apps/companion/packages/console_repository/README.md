# console_repository

Repository for the console the app controls.

- `ConsoleRepository` finds it, pairs, keeps the link and mirrors its state.
- `ConsoleState` is how the link is.
- `ConsoleClock` says where the loops are now.
- `ControlHold` is a finger on a control.

Its values and commands are those of `companion_protocol`.

It is a stub so far. Its tests may use the console's own packages, to put both
ends of the link together.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
