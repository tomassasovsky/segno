/// Data client for what the Linux kernel publishes about the running
/// machine under `/proc`: this boot's id, which reads as empty where the
/// platform has none (the macOS dev host).
library;

export 'src/boot_id.dart' show readKernelBootId;
