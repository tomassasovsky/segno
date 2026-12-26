import 'dart:async';
import 'dart:io';

/// The Pi's under-voltage alarm, as the kernel's `raspberrypi-hwmon` driver
/// publishes it: `in0_lcrit_alarm` in the hwmon directory named `rpi_volt`.
///
/// The driver asks the firmware every two seconds whether the supply was too
/// low at any moment since it last asked, and the file repeats that answer:
/// reading it clears nothing, and one short dip reads 1 for two seconds, or
/// four when it falls across two questions. So it is read every [interval],
/// one second, to see each answer.
class UndervoltageAlarm {
  /// Creates an [UndervoltageAlarm] over the `class` directory of sysfs.
  const new(
    this._sysClass, {
    this.interval = const Duration(seconds: 1),
    this.searchInterval = const Duration(seconds: 10),
  });

  final String _sysClass;

  /// How often the alarm is read.
  final Duration interval;

  /// How often it is looked for while the machine does not have it: the
  /// driver may load after the app starts.
  final Duration searchInterval;

  /// Whether the supply is too low, each time that changes. It starts out as
  /// fine, so a healthy supply says nothing. An alarm that can no longer be
  /// read is fine too. Ends at once where there is no sysfs (a Mac).
  Stream<bool> watch() {
    late final StreamController<bool> controller;
    Timer? timer;
    var cancelled = false;
    var low = false;
    File? alarm;

    Future<void> poll() async {
      alarm ??= await _find();
      final reading = await _read(alarm);
      if (cancelled) return;
      if (reading == null) alarm = null;
      final now = reading == '1';
      if (now != low) controller.add(low = now);
      timer = Timer(alarm == null ? searchInterval : interval, poll);
    }

    controller = StreamController<bool>(
      onListen: () async {
        // Not existsSync: this runs on the UI isolate.
        // ignore: avoid_slow_async_io
        final hasSysfs = await Directory(_sysClass).exists();
        if (cancelled) return;
        if (hasSysfs) {
          await poll();
        } else {
          await controller.close();
        }
      },
      onCancel: () {
        cancelled = true;
        timer?.cancel();
      },
    );
    return controller.stream;
  }

  Future<File?> _find() async {
    try {
      await for (final entry in Directory('$_sysClass/hwmon').list()) {
        if (await _read(File('${entry.path}/name')) == 'rpi_volt') {
          return File('${entry.path}/in0_lcrit_alarm');
        }
      }
    } on FileSystemException {
      // No hwmon on this machine.
    }
    return null;
  }

  Future<String?> _read(File? file) async {
    try {
      return (await file?.readAsString())?.trim();
    } on FileSystemException {
      return null;
    }
  }
}
