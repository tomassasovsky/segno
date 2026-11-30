import 'dart:convert';
import 'dart:io';

import 'package:brightness_client/src/brightness_client.dart';
import 'package:brightness_client/src/run_helper.dart';

/// Production [BrightnessClient]: shells out to `/usr/bin/segno-brightness-ctl`.
class SystemBrightnessClient implements BrightnessClient {
  /// Creates a [SystemBrightnessClient].
  ///
  /// [run] starts the helper. The composition root passes `runProcess`.
  const new({
    required this.run,
    this.helperPath = '/usr/bin/segno-brightness-ctl',
  });

  /// How a one-shot helper is started. The composition root passes
  /// `runProcess`.
  final RunHelper run;

  /// Path to the brightness helper.
  final String helperPath;

  /// How long one helper call may take: a DDC transaction is well under a
  /// second, and a hung bus must not hold the panel's level back for ever.
  /// A helper still running then is killed.
  static const timeout = Duration(seconds: 10);

  bool get _helperPresent => File(helperPath).existsSync();

  @override
  Future<bool> isSupported(String connector) async {
    if (!_helperPresent) return false;
    final json = await _runJson(['supported', '--connector', connector]);
    return json is Map && json['supported'] == true;
  }

  @override
  Future<void> set(String connector, double value) async {
    if (!_helperPresent) return;
    final pct = (value.clamp(0.0, 1.0) * 100).round();
    await _runHelper(['set', '$pct', '--connector', connector]);
  }

  Future<Object?> _runJson(List<String> args) async {
    final result = await _runHelper(args);
    final text = result.stdout.toString().trim();
    if (text.isEmpty) return null;
    return jsonDecode(text);
  }

  Future<ProcessResult> _runHelper(List<String> args) async {
    final result = await run(helperPath, args, timeout: timeout);
    if (result.exitCode != 0) {
      throw ProcessException(
        helperPath,
        args,
        '${result.stderr}'.trim().isEmpty
            ? 'brightness helper failed'
            : '${result.stderr}'.trim(),
        result.exitCode,
      );
    }
    return result;
  }
}

/// Factory: real helper on Linux when present, else unsupported.
///
/// [run] is how the real helper is started. It is ignored when this build
/// has no helper to start.
BrightnessClient createBrightnessClient({required RunHelper run}) {
  if (!Platform.isLinux) return const UnsupportedBrightnessClient();
  final system = SystemBrightnessClient(run: run);
  if (!File(system.helperPath).existsSync()) {
    return const UnsupportedBrightnessClient();
  }
  return system;
}
