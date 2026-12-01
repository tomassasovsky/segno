/// Data client for `segno-capture`'s side of the console (#1555).
///
/// `screenCaptureRequests` is what asks for a capture: SIGUSR1 on the
/// console, nothing anywhere else. `saveScreenCapture` writes one capture as
/// a PNG into `/data/capture` and keeps the newest few of that screen.
library;

export 'src/screen_capture.dart'
    show
        saveScreenCapture,
        screenCaptureDirectory,
        screenCaptureName,
        screenCaptureRequests,
        screenCapturesKept;
