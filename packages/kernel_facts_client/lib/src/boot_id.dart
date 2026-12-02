import 'dart:io';

/// This boot's kernel id, read from [path] (where Linux publishes it), or
/// empty where the platform has none. Take recovery then trusts only the
/// checkpoint.
String readKernelBootId({String path = '/proc/sys/kernel/random/boot_id'}) {
  try {
    return File(path).readAsStringSync().trim();
  } on FileSystemException {
    return '';
  }
}
