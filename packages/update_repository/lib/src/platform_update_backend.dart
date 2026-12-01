import 'package:pub_semver/pub_semver.dart';
import 'package:update_repository/src/update_manifest.dart';
import 'package:update_repository/src/update_recovery.dart';

/// The per-platform half of the update system, behind a single interface so the
/// app-facing `UpdateRepository` and `UpdateCubit` stay platform-agnostic.
///
/// Implementations:
///   * appliance (Raspberry Pi) — reads `/etc/segno/build-version`, fetches the
///     channel manifest over HTTPS, stages the signed bundle to the inactive
///     RAUC slot via a privileged helper, and reboots to apply;
///   * desktop (macOS/Windows) — drives Sparkle / WinSparkle;
///   * `UnsupportedPlatformBackend` — the inert fallback where in-app updates
///     are not offered (e.g. a generic dev Linux build).
///
/// The backend deals only in raw data and side effects; the newer-than-current
/// decision lives in `UpdateRepository`.
abstract interface class PlatformUpdateBackend {
  /// Whether this platform offers in-app updates at all. When `false`, the UI
  /// hides the update surfaces and the other members are not exercised.
  bool get isSupported;

  /// The channel this device follows (`experimental` / `production`), for
  /// display. Empty when [isSupported] is `false`.
  String get channel;

  /// Pins the device to [channel] (`experimental` / `production`). On the
  /// appliance this writes a durable override the OTA helper also reads; on
  /// unsupported platforms this is a no-op.
  Future<void> setChannel(String channel);

  /// The running semantic version. [Version.none] (`0.0.0`) when unknown.
  Future<Version> currentVersion();

  /// The semantic version already staged to the inactive slot and awaiting a
  /// restart to apply, or [Version.none] if nothing is staged.
  Future<Version> stagedVersion();

  /// Reads what the previous run left behind: a staged build that did not
  /// start, and an install that was cut off. Called once at startup, before
  /// any check; on the appliance it also clears a staged marker that can no
  /// longer be applied, so the check can offer that build again.
  Future<UpdateRecovery> recover();

  /// The version of an install that was cut off before it was staged, or
  /// `null` when there is none. [recover] reports it at startup; this asks
  /// again later, once an install the installer was still running has ended.
  /// On the appliance the helper first stages an install that RAUC finished
  /// after the app that started it was gone, so a finished install reads as
  /// staged ([stagedVersion]) rather than cut off. Never throws.
  Future<Version?> interruptedInstall();

  /// Forgets an install that was cut off, once it is retried or dropped.
  Future<void> clearInterrupted();

  /// Whether the installer itself reports an install in progress. On the
  /// appliance this is RAUC's own state, which outlives the app's record of
  /// an install: RAUC keeps writing the slot after the app restarts. False
  /// when it cannot tell. Never throws.
  Future<bool> installInProgress();

  /// Fetches and parses the channel manifest. Read-only — no download, no
  /// install — so it is safe to call automatically. Returns `null` when the
  /// server is unreachable or publishes nothing parseable.
  Future<UpdateManifest?> fetchManifest();

  /// Downloads [manifest]'s bundle, verifies it, and stages it to the inactive
  /// slot (appliance) or downloads it in the background (desktop). Emits
  /// progress in `[0, 1]`; completes when the update is fully staged. Throws on
  /// verification or transport failure, and throws a
  /// `BootPartitionReadOnlyException` when the boot partition is read-only.
  /// Cancelling the subscription stops the work and stages nothing; the
  /// cancel completes once it has stopped.
  Stream<double> downloadAndStage(UpdateManifest manifest);

  /// Where a package from a USB drive is copied before [installPackage]
  /// (#1270 Part 8); empty where packages are not supported. [recover] sweeps
  /// it, since nothing can be in flight at startup.
  String get stagingDirectory;

  /// Verifies the package copied to [path] (in [stagingDirectory]) and stages
  /// it to the inactive slot, exactly as [downloadAndStage] does, with the same
  /// progress, errors and cancel. Throws `UpdatePackageRefused` when it is
  /// unverified, not newer, or outside staging; nothing is changed then. The
  /// copy is removed however it ends.
  Stream<double> installPackage(String path);

  /// Deletes the package copied to [path] that [installPackage] will not
  /// see. Never throws: a copy that cannot be deleted is left for [recover]'s
  /// sweep.
  void discardPackage(String path);

  /// Halts the console. Returns once the halt is queued; throws on failure,
  /// an `UpdateInstallingException` when the installer refused because an
  /// install is in progress (#1498).
  Future<void> powerOff();

  /// Restarts the console, into a staged update when one is staged. Throws
  /// as [powerOff] does.
  Future<void> reboot();
}
