# controller_source

The controller-source contract shared by `midi_device_repository` and
`controller_repository`. `ControllerSource` is the interface a capture
implements. `RawControllerInput`, `MidiInputMessage`, and `MappingTrigger`
are the values that cross that boundary. The mapping decoder and engine stay
in `controller_repository`.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
