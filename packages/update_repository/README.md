# update_repository

Repository for software updates. `UpdateRepository` decides whether a
published update is newer than what is running or already staged, and passes
everything else to a `PlatformUpdateBackend`. The app's `UpdateCubit` drives
it. `createPlatformUpdateBackend` picks the backend: the
`AppliancePlatformBackend` on the Raspberry Pi appliance, over the
`ApplianceEnv` data client from `appliance_client`, and the inert
`UnsupportedPlatformBackend` everywhere else.

## Usage

```dart
import 'package:spawn_process/spawn_process.dart';
import 'package:update_repository/system.dart';
import 'package:update_repository/update_repository.dart';

// The composition root builds the client with posix_spawn runners
// (lib/app/run_segno.dart passes its startUpdateHelper).
final env = SystemApplianceEnv(run: runProcess, start: startUpdateHelper);
final updates = UpdateRepository(
  backend: createPlatformUpdateBackend(env: env),
);

if (updates.isSupported) {
  final recovery = await updates.recover(); // once, at startup
  final manifest = await updates.checkForUpdate(); // never downloads
  if (manifest != null) {
    // Only after the user asks for it:
    await for (final progress in updates.downloadAndStage(manifest)) {
      print('${(progress * 100).round()}%');
    }
  }
}
```

## Notes

- `checkForUpdate` returns a manifest only when its version is strictly
  greater, by semver precedence, than both the running and the staged
  version. `1.2.0` is newer than `1.2.0-experimental.7`.
- `UpdateManifest.fromJson` returns `null` when `version` is not valid semver
  or `bundle` is missing. The bundle's signature is checked by the backend;
  the manifest only says what is available.
- `normalizeUpdateChannel` maps any value other than `experimental` to
  `production`.
- On the appliance, the backend stages the signed RAUC bundle to the inactive
  slot through the `segno-update-ctl` helper. The reboot that applies it
  belongs to the app's power flow.
- `package:update_repository/system.dart` is for the composition root: it
  exports `SystemApplianceEnv`, `createPlatformUpdateBackend` and the
  helper's path, which the app's `isAppliance()` checks. The helper's
  refusals (`BootPartitionReadOnlyException`, `UpdatePackageRefused`,
  `UpdateInstallingException`) come from `appliance_client` and are
  re-exported by the main library.
- `discardPackage` deletes a USB package copy the helper will not see (a
  copy that finished just as the user cancelled).
- `powerOff` and `reboot` halt and restart the console through the
  backend; the app's power flow calls them after the save. A console that
  offers no updates still has them: `createPlatformUpdateBackend` gives the
  inert backend the env's helper calls.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
