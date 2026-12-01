import 'dart:io';

/// Reads the kernel file [name] under `/proc` (`stat`, `uptime`).
typedef ProcRead = Future<String> Function(String name);

/// How to read the files the CPU load is counted from, `stat` and `uptime`
/// under [proc]; null where the kernel has neither (macOS, Windows).
ProcRead? openCpuLoadReader({String proc = '/proc'}) {
  if (!File('$proc/stat').existsSync() || !File('$proc/uptime').existsSync()) {
    return null;
  }
  return (name) => File('$proc/$name').readAsString();
}
