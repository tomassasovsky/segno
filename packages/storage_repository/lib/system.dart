/// What the composition root constructs: the USB storage client, the
/// engine's volume reading, and the native storage IO this repository syncs
/// and renames with, which the performance recorder and the backing asset
/// store take too.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
export 'package:usb_storage_client/usb_storage_client.dart'
    show createUsbStorageClient;

export 'src/engine_volume_space.dart';
