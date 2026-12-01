import 'dart:io';

/// This boot's kernel id (`/proc/sys/kernel/random/boot_id`), or empty
/// where the platform has none. Recovery then trusts only the checkpoint.
String readKernelBootId() {
  try {
    return File('/proc/sys/kernel/random/boot_id').readAsStringSync().trim();
  } on FileSystemException {
    return '';
  }
}
