/// Data client for what the Linux kernel publishes about the running
/// machine under `/proc`: this boot's id, and the files the CPU load is
/// counted from. Where the platform has neither (the macOS dev host), the
/// boot id reads as empty and there is no CPU load reader.
library;

export 'src/boot_id.dart' show readKernelBootId;
export 'src/cpu_load_reader.dart' show ProcRead, openCpuLoadReader;
