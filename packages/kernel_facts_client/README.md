# kernel_facts_client

Data client for what the Linux kernel publishes about the running machine
under `/proc`. `readKernelBootId` reads this boot's id
(`/proc/sys/kernel/random/boot_id`), which take recovery compares with a
take's checkpoint, and `openCpuLoadReader` returns a reader for the `stat`
and `uptime` files the console's CPU load is counted from. The app reaches
them in `lib/app/run_segno.dart` through
`package:console_facts_repository/system.dart` and
`package:cpu_load_repository/system.dart`.

## Usage

```dart
import 'package:kernel_facts_client/kernel_facts_client.dart';

Future<void> printMachine() async {
  print('boot ${readKernelBootId()}');
  final read = openCpuLoadReader();
  if (read != null) print((await read('uptime')).trim());
}
```

## Notes

- Where the platform has no boot id (the macOS dev host), it reads as empty,
  and take recovery then trusts only the checkpoint.
- `openCpuLoadReader` returns null when `/proc/stat` or `/proc/uptime` is
  missing, so the CPU load readout stays hidden there.
- Both take the path to read for tests; the defaults are the kernel's.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
