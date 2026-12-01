import 'dart:io';

/// Where Linux publishes this boot's id.
const kKernelBootIdPath = '/proc/sys/kernel/random/boot_id';

/// This boot's kernel id, read from [path], or empty where the platform has
/// none. Take recovery then trusts only the checkpoint.
String readKernelBootId({String path = kKernelBootIdPath}) {
  try {
    return File(path).readAsStringSync().trim();
  } on FileSystemException {
    return '';
  }
}
