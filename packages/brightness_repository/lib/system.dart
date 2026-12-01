/// The brightness and display-output clients the composition root builds.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:brightness_client/brightness_client.dart'
    show createBrightnessClient, createDisplayOutputs;
// runProcess too, so the composition root builds this repository's client
// through this library rather than another repository's.
export 'package:spawn_process/spawn_process.dart' show runProcess;
