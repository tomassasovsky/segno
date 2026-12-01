/// What the composition root constructs: the USB storage client.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:usb_storage_client/usb_storage_client.dart'
    show createUsbStorageClient;
