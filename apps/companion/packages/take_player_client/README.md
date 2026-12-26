# take_player_client

Data client that plays audio files on one shared clock. It is the only package
that names flutter_soloud, whose version is pinned because it changes behaviour
in minor releases. `SoLoudTakePlayer` does not work yet.

No test may start the audio engine: a machine without a sound device refuses it.
`package:take_player_client/testing.dart` has a fake whose clock a test moves.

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

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
