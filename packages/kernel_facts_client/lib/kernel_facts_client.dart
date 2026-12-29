/// Data client for what the Linux kernel publishes about the running
/// machine: this boot's id, which reads as empty where the platform has none
/// (the macOS dev host), and whether a sound card shares its USB controller
/// with a touch screen.
library;

export 'src/boot_id.dart' show readKernelBootId;
export 'src/usb_controller.dart' show soundCardSharesTouchController;
