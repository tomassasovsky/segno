import 'dart:async';

import 'package:pub_semver/pub_semver.dart';
import 'package:update_repository/src/platform_update_backend.dart';
import 'package:update_repository/src/update_manifest.dart';
import 'package:update_repository/src/update_recovery.dart';

/// App-facing entry point to the update system. Thin orchestration over a
/// [PlatformUpdateBackend]: it owns the "is this actually newer?" policy so the
/// backends stay dumb and the presentation layer stays platform-agnostic.
///
/// It also holds what the two ways of installing must know of each other:
/// an online update and a package from a USB drive. Each refuses while the
/// other runs.
class UpdateRepository {
  /// Creates an [UpdateRepository] over [_backend].
  new({required this._backend});

  final PlatformUpdateBackend _backend;

  final _usbInstallReports = StreamController<UsbInstallReport>.broadcast(
    sync: true,
  );

  /// Whether an online update is downloading, or an install an earlier run
  /// started is still running. The online update flow keeps it, and a USB
  /// install reads it before it starts.
  bool onlineInstallBusy = false;

  /// The drive the last package staged from USB came from, as its volume
  /// generation. The USB install keeps it, and the online flow reads it when
  /// it hears [UsbInstallReport.staged].
  int? stagedDrive;

  /// What the USB install reports, for the online update flow: a copy or an
  /// install started or ended, or a package was staged.
  Stream<UsbInstallReport> get usbInstallReports => _usbInstallReports.stream;

  /// The USB install says [report]. A report sent after the page that ran
  /// the install has gone still reaches the online update flow.
  void reportUsbInstall(UsbInstallReport report) =>
      _usbInstallReports.add(report);

  /// Whether in-app updates are offered on this platform.
  bool get isSupported => _backend.isSupported;

  /// The channel this device follows, for display.
  String get channel => _backend.channel;

  /// Pins the device to [channel] (`experimental` / `production`).
  Future<void> setChannel(String channel) => _backend.setChannel(channel);

  /// The running semantic version ([Version.none] when unknown).
  Future<Version> currentVersion() => _backend.currentVersion();

  /// The version staged and awaiting a restart ([Version.none] if none).
  Future<Version> stagedVersion() => _backend.stagedVersion();

  /// What the previous run left behind: a staged build that did not start
  /// and an install that was cut off. Call once at startup, before
  /// [checkForUpdate].
  Future<UpdateRecovery> recover() => _backend.isSupported
      ? _backend.recover()
      : Future.syncValue(const UpdateRecovery());

  /// The install that was cut off, asked again after the installer finished
  /// one; see [PlatformUpdateBackend.interruptedInstall]. `null` where
  /// updates are not supported.
  Future<Version?> interruptedInstall() =>
      _backend.isSupported ? _backend.interruptedInstall() : Future.value();

  /// Forgets an install that was cut off.
  Future<void> clearInterrupted() => _backend.clearInterrupted();

  /// Whether the installer itself reports an install in progress; see
  /// [PlatformUpdateBackend.installInProgress]. False where updates are not
  /// supported.
  Future<bool> installInProgress() => _backend.isSupported
      ? _backend.installInProgress()
      : Future.syncValue(false);

  /// Read-only availability check. Returns the manifest only when it advertises
  /// a version with strictly greater semver precedence than both the running
  /// and any already-staged version; otherwise (up to date, already staged, or
  /// nothing published) `null`.
  ///
  /// Safe to call automatically — it never downloads or installs.
  Future<UpdateManifest?> checkForUpdate() async {
    if (!_backend.isSupported) return null;
    final manifest = await _backend.fetchManifest();
    if (manifest == null) return null;
    final current = await _backend.currentVersion();
    final staged = await _backend.stagedVersion();
    if (manifest.version <= current || manifest.version <= staged) return null;
    return manifest;
  }

  /// Downloads, verifies, and stages [manifest] to the inactive slot, emitting
  /// progress in `[0, 1]`. Opt-in: only call in response to a user action.
  Stream<double> downloadAndStage(UpdateManifest manifest) =>
      _backend.downloadAndStage(manifest);

  /// Where a package from a USB drive is copied before [installPackage].
  String get stagingDirectory => _backend.stagingDirectory;

  /// Verifies and stages the package copied to [path]; see
  /// [PlatformUpdateBackend.installPackage].
  Stream<double> installPackage(String path) => _backend.installPackage(path);

  /// Deletes a package copied to [path] that [installPackage] will not see;
  /// see [PlatformUpdateBackend.discardPackage].
  void discardPackage(String path) => _backend.discardPackage(path);

  /// Halts the console; see [PlatformUpdateBackend.powerOff]. Only the power
  /// flow calls it, after the save.
  Future<void> powerOff() => _backend.powerOff();

  /// Restarts the console, into a staged update when one is staged; see
  /// [PlatformUpdateBackend.reboot]. Only the power flow calls it.
  Future<void> reboot() => _backend.reboot();
}

/// What a USB install tells the online update flow.
enum UsbInstallReport {
  /// A package's copy or install started: online updates and restart hold
  /// off.
  started,

  /// It ended, staged or not.
  ended,

  /// A package was staged and waits in Ready to install, as a download does.
  staged,
}
