/// Data client for the screen link between the console's two Flutter
/// engines.
///
/// `ScreenLinkMain` is the main screen's end (`MainScreenLink`), and
/// `ReadoutScreenLink` the readout's. They find each other through
/// `dart:ui`'s isolate name registry (`IsolateNameServerDirectory`) and
/// exchange the wire's plain maps.
library;

export 'src/main_screen_link.dart'
    show MainScreenLink, NoopMainScreenLink, waveformFramePayload;
export 'src/readout_screen_link.dart'
    show ReadoutCalibration, ReadoutScreenLink;
export 'src/screen_link.dart'
    show
        IsolateNameServerDirectory,
        PortDirectory,
        ScreenLinkOp,
        packSamples,
        screenLinkMainPort,
        screenLinkReadoutPort,
        sendableCopy,
        unpackSamples;
export 'src/screen_link_main.dart' show ScreenLinkMain;
