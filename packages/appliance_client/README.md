# appliance_client

Data client for the Segno appliance's update boundary. `ApplianceEnv` is what
`update_repository`'s appliance backend reads and runs: the marker files
(`/etc/segno/build-version`, the channel files, the staged-version marker),
the channel manifest over HTTPS, and the privileged `segno-update-ctl` helper
the appliance image installs. `SystemApplianceEnv` is the implementation. The
app constructs it in `lib/app/run_segno.dart` through
`package:update_repository/system.dart`, with runners that start the helper
through posix_spawn, and passes it to the update backend.

## Usage

```dart
import 'package:appliance_client/appliance_client.dart';
import 'package:spawn_process/spawn_process.dart';

Future<RunningUpdateHelper> startHelper(
  String executable,
  List<String> arguments,
) async {
  final process = await startProcess(executable, arguments);
  return (
    stdout: process.stdout,
    stderr: process.stderr,
    exitCode: process.exitCode,
    kill: process.kill,
  );
}

Future<void> stageRelease() async {
  const env = SystemApplianceEnv(run: runProcess, start: startHelper);
  await for (final progress in env.stage('0.7.0')) {
    print('${(progress * 100).round()}%');
  }
}
```

## Notes

- The helper's verbs answer with an exit code and, for some, one JSON line.
  This package decodes them: exit 3 from `install` is a
  `BootPartitionReadOnlyException`, exit 4 from `install-file` with its JSON
  reason is an `UpdatePackageRefused`, and exit 5 from `reboot` or
  `poweroff` is an `UpdateInstallingException`. Keep the codes in step with
  `segno-update-ctl`.
- `stage` and `stageFile` republish the helper's `PROGRESS <0-100>` lines as
  `[0, 1]`. Cancelling the subscription sends the helper SIGTERM and
  completes once it has exited, even when the cancel comes while the helper
  is still starting (#1696).
- The verbs that answer with JSON (`attempt`, `install-state`,
  `reconcile-staged`) never throw: a missing or older helper reads as no
  answer.
- Nothing here starts a process itself. The runners come from the
  composition root, which uses `spawn_process`: on the appliance a `fork()`
  of the app stalls the real-time audio thread (#1367).
- Channels, versions and the manifest are not here; they belong to
  `update_repository`.

## Testing

Pure Dart package:

```sh
dart test
```

The tests fake the helper runs. One test changes a directory's mode with `chmod`.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
