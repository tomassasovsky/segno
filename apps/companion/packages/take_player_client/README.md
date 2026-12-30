# take_player_client

Data client that plays audio files on one shared clock. It is the only package
that names flutter_soloud, whose version is pinned because it changes behaviour
in minor releases.

`package:take_player_client/testing.dart` has a fake whose clock a test moves.

## The engine

- Its volume has one fade at a time, drawn from the end of one block of 512
  frames to the next. `ScheduledVoice` gives it the lines of a `VoicePlan` one
  after the other. A voice that rises from silence starts 20 ms early, unheard,
  so that it does not step up inside a block.
- Its clock moves once for each block and stops with the device. `HeardClock`
  fills in between, and the device runs on until `stopAll`.
- Its pan is 3 dB quieter in the middle than the console's, so the player sets
  the two sides itself.

## The build

flutter_soloud builds its C++ in every `flutter test`, `run` and `build` of a
package that reaches it, and needs clang. By default it also downloads codecs
from GitHub. `hooks.user_defines` in a pubspec turns that off, but only in the
package that is tested or built, so the app and both repositories that use the
player repeat it.

## Testing

```sh
flutter test
```

No other test may start the audio engine: a machine without a sound device
refuses it. The one tagged `engine` does. It needs Linux with ALSA, brings a
sound device that writes to a pipe, and reads what the engine mixed:

```sh
flutter test --tags engine --run-skipped
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
