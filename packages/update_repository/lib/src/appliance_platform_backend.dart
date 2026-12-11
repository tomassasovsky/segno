import 'dart:convert';

import 'package:appliance_client/appliance_client.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:update_repository/src/platform_update_backend.dart';
import 'package:update_repository/src/update_channel.dart';
import 'package:update_repository/src/update_manifest.dart';
import 'package:update_repository/src/update_recovery.dart';

/// The Raspberry Pi appliance update backend. Reads the running semantic
/// version and channel from marker files, fetches the channel manifest over
/// HTTPS, and delegates the privileged download/stage to the
/// `segno-update-ctl` helper (via the injected [ApplianceEnv]). The restart
/// that boots a staged slot is the power flow's, which saves first.
///
/// Channel resolution (same order as the shell helpers):
///   1. [channelOverrideFile] on `/data` (user toggle; survives OS updates)
///   2. [channelFile] baked into the image (`/etc/segno/update-channel`)
///   3. `production`
///
/// [isSupported] additionally requires the helper to be present, so on a build
/// that hasn't shipped it the update UI stays hidden rather than offering a
/// stage that would fail.
class AppliancePlatformBackend implements PlatformUpdateBackend {
  /// Creates an [AppliancePlatformBackend]. All paths and the base URL are
  /// overridable for tests. `env` is the appliance boundary the composition
  /// root builds.
  new({
    required this._env,
    this.baseUrl = 'https://segno.aquiles.dev/updates/appliance',
    this.versionFile = '/etc/segno/build-version',
    this.channelFile = '/etc/segno/update-channel',
    this.channelOverrideFile = '/data/segno/update-channel',
    this.stagedFile = '/data/.ota-staged-version',
    this.helperPath = kApplianceHelperPath,
  });

  final ApplianceEnv _env;

  /// Base URL of the per-channel update tree (`<baseUrl>/<channel>/…`).
  final String baseUrl;

  /// Path to the running semantic version, baked by CI.
  final String versionFile;

  /// Path to the image-baked channel (`experimental` / `production`).
  final String channelFile;

  /// Writable channel override (Settings toggle). Survives A/B OS updates.
  final String channelOverrideFile;

  /// Path (on `/data`, surviving OS updates) to the staged semantic version.
  final String stagedFile;

  /// Path to the privileged update helper; its presence gates [isSupported].
  final String helperPath;

  @override
  bool get isSupported =>
      _env.existsSync(versionFile) && _env.existsSync(helperPath);

  @override
  String get channel {
    final override = _env.readTextSync(channelOverrideFile)?.trim();
    if (override != null && override.isNotEmpty) {
      return normalizeUpdateChannel(override);
    }
    final baked = _env.readTextSync(channelFile)?.trim();
    if (baked == null || baked.isEmpty) return 'production';
    return normalizeUpdateChannel(baked);
  }

  @override
  Future<void> setChannel(String channel) async {
    final normalized = normalizeUpdateChannel(channel);
    _env.writeTextSync(channelOverrideFile, '$normalized\n');
  }

  @override
  Future<Version> currentVersion() async => _readVersion(versionFile);

  @override
  Future<Version> stagedVersion() async => _readVersion(stagedFile);

  /// Reconciles the staged marker, once per start: a marker left by a
  /// tryboot that did not take is dropped so the check can offer the build
  /// again, and the version it named is the one that rolled back. The
  /// marker is read first because the reconcile removes it.
  @override
  Future<UpdateRecovery> recover() async {
    // Nothing is copied or installed at startup: whatever is in staging is a
    // part or a package a crash left behind.
    _env.clearDirectorySync(stagingDirectory);
    final staged = _readVersion(stagedFile);
    final reason = await _env.reconcileStaged();
    return UpdateRecovery(
      rolledBack: reason == 'tryboot-not-taken' && staged != Version.none
          ? staged
          : null,
      interrupted: await interruptedInstall(),
    );
  }

  /// The helper's `attempt`, which first stages an install RAUC finished
  /// after its helper was killed (#1507).
  @override
  Future<Version?> interruptedInstall() async {
    final attempt = _parse(await _env.updateAttempt());
    return attempt == Version.none ? null : attempt;
  }

  @override
  Future<void> clearInterrupted() => _env.clearUpdateAttempt();

  @override
  Future<bool> installInProgress() => _env.raucInstalling();

  Version _readVersion(String path) => _parse(_env.readTextSync(path));

  Version _parse(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return Version.none;
    try {
      return Version.parse(text);
    } on FormatException {
      return Version.none;
    }
  }

  @override
  Future<UpdateManifest?> fetchManifest() async {
    final body = await _env.httpGetText(
      Uri.parse('$baseUrl/$channel/manifest.json'),
    );
    if (body == null) return null;
    try {
      final json = jsonDecode(body);
      return json is Map<String, dynamic>
          ? UpdateManifest.fromJson(json)
          : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Stream<double> downloadAndStage(UpdateManifest manifest) =>
      _env.stage(manifest.version.toString());

  @override
  String get stagingDirectory => kUpdateStagingDirectory;

  @override
  Stream<double> installPackage(String path) => _env.stageFile(path);

  @override
  void discardPackage(String path) => _env.deleteFileSync(path);

  @override
  Future<void> powerOff() => _env.powerOff();

  @override
  Future<void> reboot() => _env.reboot();
}
