# kernel_facts_client

Data client for what the Linux kernel publishes about the running machine
under `/proc` and `/sys`. `readKernelBootId` reads this boot's id
(`/proc/sys/kernel/random/boot_id`), which take recovery compares with a
take's checkpoint. `soundCardSharesTouchController` says whether an audio
interface is on the same USB controller as a touch screen, which on the
console means it is in the wrong port. The app reaches both in `lib/app/run_segno.dart` through
`package:console_facts_repository/system.dart`.

## Usage

```dart
import 'package:kernel_facts_client/kernel_facts_client.dart';

void printMachine() {
  print('boot ${readKernelBootId()}');
}
```

## Notes

- Where the platform has no boot id (the macOS dev host), it reads as empty,
  and take recovery then trusts only the checkpoint.
- A sound card that is not on USB, or anything under `/sys` that cannot be
  read, counts as not sharing.
- Both take the path to read for tests; the default is the kernel's.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
