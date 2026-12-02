import 'package:pub_semver/pub_semver.dart';
import 'package:update_repository/src/platform_update_backend.dart';
import 'package:update_repository/src/update_manifest.dart';
import 'package:update_repository/src/update_recovery.dart';

/// The inert backend for platforms that do not offer in-app updates (a generic
/// dev Linux build, tests, or any host without an appliance/desktop backend
/// wired up). [isSupported] is `false`, so the UI hides its update surfaces;
/// the action members throw if ever called, since they must not be reachable.
///
/// A console can still be halted and restarted when it offers no updates, so
/// [powerOff] and [reboot] run the calls given here; without them they throw
/// an [UnsupportedError] too.
class UnsupportedPlatformBackend implements PlatformUpdateBackend {
  /// Creates an [UnsupportedPlatformBackend] that halts with [_powerOff] and
  /// restarts with [_reboot].
  const new({this._powerOff, this._reboot});

  final Future<void> Function()? _powerOff;
  final Future<void> Function()? _reboot;

  @override
  bool get isSupported => false;

  @override
  String get channel => '';

  @override
  Future<void> setChannel(String channel) async {}

  @override
  Future<Version> currentVersion() async => Version.none;

  @override
  Future<Version> stagedVersion() async => Version.none;

  @override
  Future<UpdateRecovery> recover() async => const UpdateRecovery();

  @override
  Future<Version?> interruptedInstall() async => null;

  @override
  Future<void> clearInterrupted() async {}

  @override
  Future<bool> installInProgress() async => false;

  @override
  Future<UpdateManifest?> fetchManifest() async => null;

  @override
  Stream<double> downloadAndStage(UpdateManifest manifest) =>
      Stream<double>.error(
        UnsupportedError('in-app updates are not supported on this platform'),
      );

  @override
  String get stagingDirectory => '';

  @override
  Stream<double> installPackage(String path) => Stream<double>.error(
    UnsupportedError('in-app updates are not supported on this platform'),
  );

  /// Nothing is ever copied here, since [stagingDirectory] is empty.
  @override
  void discardPackage(String path) {}

  @override
  Future<void> powerOff() =>
      _powerOff?.call() ??
      Future.error(UnsupportedError('this console cannot be powered off'));

  @override
  Future<void> reboot() =>
      _reboot?.call() ??
      Future.error(UnsupportedError('this console cannot be restarted'));
}
