/// Both ends of the screen link, for the composition root: the main
/// screen's and the readout screen's, and the link to no readout.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client.
library;

export 'package:screen_link_client/screen_link_client.dart'
    show NoopMainScreenLink, PortDirectory, ReadoutScreenLink, ScreenLinkMain;
