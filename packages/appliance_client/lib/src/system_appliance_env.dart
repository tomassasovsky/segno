import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:appliance_client/src/appliance_env.dart';
import 'package:appliance_client/src/boot_partition_read_only_exception.dart';
import 'package:appliance_client/src/update_installing_exception.dart';
import 'package:appliance_client/src/update_package_refused.dart';
import 'package:meta/meta.dart';
import 'package:pub_semver/pub_semver.dart';

/// Runs the update helper to its end: the exit code, and stdout and stderr
/// decoded as UTF-8.
typedef RunUpdateHelper = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// A started update helper: its output, its exit, and a way to stop it.
typedef RunningUpdateHelper = ({
  Stream<List<int>> stdout,
  Stream<List<int>> stderr,
  Future<int> exitCode,
  bool Function([ProcessSignal signal]) kill,
});

/// Starts the update helper and hands back its pipes.
typedef StartUpdateHelper = Future<RunningUpdateHelper> Function(
  String executable,
  List<String> arguments,
);

/// The production [ApplianceEnv]: real files, HTTP, and the privileged helper.
///
/// The helper (`segno-update-ctl`, shipped by the appliance image) does the
/// RAUC work. On the single-purpose appliance the kiosk app runs as root, so
/// the helper is invoked directly — no pkexec/polkit/setuid. The composition
/// root passes runners that use posix_spawn, never `dart:io` `Process`, which
/// forks the app and stalls the audio thread (#1367). The policy over it
/// (channels, versions, the manifest) is `update_repository`'s
/// `AppliancePlatformBackend`.
class SystemApplianceEnv implements ApplianceEnv {
  /// Creates a [SystemApplianceEnv]. [helperPath] is the update helper;
  /// `run` runs it to its end and `start` starts it for a streamed verb.
  const new({
    required this._run,
    required this._start,
    this.helperPath = kApplianceHelperPath,
  });

  /// Path to the update helper (run directly; the appliance app is root).
  final String helperPath;

  final RunUpdateHelper _run;
  final StartUpdateHelper _start;

  @override
  String? readTextSync(String path) {
    try {
      return File(path).readAsStringSync();
    } on IOException {
      return null;
    }
  }

  @override
  void writeTextSync(String path, String contents) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    // Beside it, then in its place: a full drive leaves the old one whole.
    File('$path.part')
      ..writeAsStringSync(contents, flush: true)
      ..renameSync(path);
  }

  @override
  bool existsSync(String path) => File(path).existsSync();

  @override
  Future<String?> httpGetText(Uri url) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(url);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) return null;
      return await response.transform(utf8.decoder).join();
    } on Exception {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Stream<double> stage(String version) => _runHelper(['install', version]);

  @override
  Stream<double> stageFile(String path) => _runHelper(['install-file', path]);

  @override
  void clearDirectorySync(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) return;
    for (final entity in directory.listSync(followLinks: false)) {
      try {
        entity.deleteSync(recursive: true);
      } on FileSystemException {
        // Left for the next start: a sweep must not stop the boot.
      }
    }
  }

  @override
  void deleteFileSync(String path) {
    try {
      File(path).deleteSync();
    } on FileSystemException {
      // Gone already, or the next start's sweep takes it.
    }
  }

  /// Runs the privileged helper with [args], republishing its
  /// `PROGRESS <0-100>` lines as `[0, 1]` and failing with the collected
  /// stderr on a non-zero exit: a [BootPartitionReadOnlyException] for
  /// [kBootReadOnlyExitCode], a [ProcessException] otherwise.
  ///
  /// Cancelling the subscription sends the helper SIGTERM and completes once
  /// it has exited, so whatever the helper leaves behind on a kill is in
  /// place by the time the caller goes on. That holds for a cancel while the
  /// helper is still starting too: the helper can be running before
  /// [_start] returns it (#1696).
  Stream<double> _runHelper(List<String> args) {
    late final Future<RunningUpdateHelper> starting;
    var cancelled = false;
    late final StreamController<double> controller;

    Future<void> run() async {
      try {
        final started = await (starting = _start(helperPath, args));
        // A cancel stops the helper itself, once it has the process.
        if (cancelled) return;
        final stderrLines = <String>[];
        final stderrDone = started.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .forEach(stderrLines.add);
        final progress = RegExp(r'^PROGRESS\s+(\d+)');
        String? refusal;
        await for (final line
            in started.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          if (line.startsWith('{')) refusal = line;
          final match = progress.firstMatch(line);
          if (match != null && !cancelled) {
            controller.add((int.parse(match.group(1)!) / 100).clamp(0.0, 1.0));
          }
        }
        final code = await started.exitCode;
        await stderrDone;
        if (cancelled) return;
        if (code != 0) {
          final reason = stderrLines.isEmpty
              ? 'update helper failed'
              : stderrLines.join('\n');
          controller.addError(switch (code) {
            kBootReadOnlyExitCode => BootPartitionReadOnlyException(reason),
            kInstallFileRefusedExitCode when refusal != null => packageRefusal(
              refusal,
            ),
            _ => ProcessException(helperPath, args, reason, code),
          });
        } else {
          controller.add(1);
        }
      } on Object catch (error, stack) {
        if (!cancelled) controller.addError(error, stack);
      } finally {
        if (!cancelled) await controller.close();
      }
    }

    controller = StreamController<double>(
      onListen: () => unawaited(run()),
      onCancel: () async {
        cancelled = true;
        final RunningUpdateHelper running;
        try {
          running = await starting;
        } on Object {
          // The helper never started; run() reports nothing after a cancel.
          return;
        }
        running.kill();
        // Waits for the exit, not for its status: a status that could not be
        // collected must not turn a cancel into an error.
        await running.exitCode.then<void>((_) {}, onError: (Object _) {});
      },
    );
    return controller.stream;
  }

  @override
  Future<String?> updateAttempt() async {
    final json = await _runJson(const ['attempt']);
    final version = json?['version'];
    return version is String && version.isNotEmpty ? version : null;
  }

  @override
  Future<void> clearUpdateAttempt() async {
    try {
      await _run(helperPath, const ['clear-attempt']);
    } on Exception {
      // Helper missing / old image — there is no marker to clear.
    }
  }

  @override
  Future<bool> raucInstalling() async {
    final json = await _runJson(const ['install-state']);
    return json?['installing'] == true;
  }

  @override
  Future<void> reboot() => _runPowerVerb('reboot');

  @override
  Future<void> powerOff() => _runPowerVerb('poweroff');

  /// Runs `reboot` or `poweroff`. They return once systemd has queued the
  /// reset (neither verb waits for it, #1553), and throw on a refusal or a
  /// failure: an [UpdateInstallingException] when RAUC is installing, a
  /// [ProcessException] otherwise.
  Future<void> _runPowerVerb(String verb) async {
    final result = await _run(helperPath, [verb]);
    if (result.exitCode == 0) return;
    if (result.exitCode == kUpdateInstallingExitCode) {
      throw UpdateInstallingException('${result.stderr}'.trim());
    }
    throw ProcessException(
      helperPath,
      [verb],
      '${result.stderr}',
      result.exitCode,
    );
  }

  @override
  Future<String?> reconcileStaged() async {
    final json = await _runJson(const ['reconcile-staged']);
    if (json == null || json['cleared'] != true) return null;
    final reason = json['reason'];
    return reason is String ? reason : null;
  }

  /// Runs a helper verb that answers with one JSON object, or returns `null`
  /// when the helper is missing, fails, or prints anything else (an old
  /// image without the verb).
  Future<Map<String, dynamic>?> _runJson(List<String> args) async {
    try {
      final result = await _run(helperPath, args);
      if (result.exitCode != 0) return null;
      final json = jsonDecode('${result.stdout}'.trim());
      return json is Map<String, dynamic> ? json : null;
    } on Exception {
      return null;
    }
  }
}

/// The helper's `install-file` refusal line as the exception the app shows:
/// `{"error":"unverified"}`, `{"error":"not-newer","version":"<v>"}` or
/// `{"error":"outside-staging"}`. Anything else reads as unverified: a
/// package the helper would not take is not one it vouched for.
@visibleForTesting
UpdatePackageRefused packageRefusal(String line) {
  Map<String, dynamic>? json;
  try {
    final decoded = jsonDecode(line);
    if (decoded is Map<String, dynamic>) json = decoded;
  } on FormatException {
    json = null;
  }
  Version? version;
  final raw = json?['version'];
  if (raw is String) {
    try {
      version = Version.parse(raw);
    } on FormatException {
      version = null;
    }
  }
  return switch (json?['error']) {
    'not-newer' => UpdatePackageRefused(
      UpdatePackageRefusal.notNewer,
      version: version,
    ),
    'outside-staging' => const UpdatePackageRefused(
      UpdatePackageRefusal.outsideStaging,
    ),
    _ => const UpdatePackageRefused(UpdatePackageRefusal.unverified),
  };
}
