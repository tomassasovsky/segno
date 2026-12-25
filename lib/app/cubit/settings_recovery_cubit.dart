import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart' show EngineResult;
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/model/owned_setting.dart';

/// What a settings owner or the mix owner reported that the shell says.
sealed class SettingsRecoveryNotice extends Equatable {
  const new();
}

/// [setting] owes a value it could not keep: must-act, with Retry, until
/// the owner is ready again.
final class OwnedRecoveryRequired extends SettingsRecoveryNotice {
  /// Creates an [OwnedRecoveryRequired].
  const new(this.setting);

  /// The setting that owes its value.
  final OwnedSetting setting;

  @override
  List<Object?> get props => [setting];
}

/// [setting] refused a change. [ready] says whether the owner was ready when
/// it refused, which ends a recovery that resolved without its Retry.
final class OwnedRefused extends SettingsRecoveryNotice {
  /// Creates an [OwnedRefused].
  const new(this.setting, {required this.ready});

  /// The setting that refused the change.
  final OwnedSetting setting;

  /// Whether the owner was ready when it refused.
  final bool ready;

  @override
  List<Object?> get props => [setting, ready];
}

/// [setting] no longer owes anything: a restart replay or a Retry resolved
/// it.
final class OwnedRecovered extends SettingsRecoveryNotice {
  /// Creates an [OwnedRecovered].
  const new(this.setting);

  /// The setting that recovered.
  final OwnedSetting setting;

  @override
  List<Object?> get props => [setting];
}

/// The mix owes a value it could not keep. [stopped] says whether audio was
/// stopped to protect the settings.
final class MixRecoveryRequired extends SettingsRecoveryNotice {
  /// Creates a [MixRecoveryRequired].
  const new({required this.stopped});

  /// Whether audio was stopped to protect the settings.
  final bool stopped;

  @override
  List<Object?> get props => [stopped];
}

/// The mix refused a change: it was not saved ([notSaved]) or not applied.
/// [recoveryRequired] says whether a recovery still stands, [overBudget]
/// whether it was refused because its effects do not fit.
final class MixRefused extends SettingsRecoveryNotice {
  /// Creates a [MixRefused].
  const new({
    required this.notSaved,
    required this.recoveryRequired,
    this.overBudget = false,
  });

  /// Whether the change was not saved, rather than not applied.
  final bool notSaved;

  /// Whether a mix recovery still stands.
  final bool recoveryRequired;

  /// Whether the effects the change would run do not fit (SEG-256).
  final bool overBudget;

  @override
  List<Object?> get props => [notSaved, recoveryRequired, overBudget];
}

/// A Retry resolved the mix's recovery.
final class MixRecovered extends SettingsRecoveryNotice {
  /// Creates a [MixRecovered].
  const new();

  @override
  List<Object?> get props => [];
}

/// The latest thing the settings owners reported, numbered so each report
/// is a new state.
class SettingsRecoveryState extends Equatable {
  /// Creates a [SettingsRecoveryState].
  const new({this.serial = 0, this.notice});

  /// How many reports came before this one.
  final int serial;

  /// The latest report; null before the first.
  final SettingsRecoveryNotice? notice;

  @override
  List<Object?> get props => [serial, notice];
}

/// The settings owners' and the mix owner's failures and recoveries (#1562),
/// for the shell to say, and their Retry.
///
/// A value an owner owes is a recovery that stands until the owner is ready
/// again; a change it refused passes by. Superseded outcomes say nothing.
/// Every report that says something is logged.
class SettingsRecoveryCubit extends Cubit<SettingsRecoveryState> {
  /// Follows [owners] and [mix].
  new({
    required SettingsOwners owners,
    required MixSettingsCoordinator mix,
    required this._log,
  }) : _owners = {for (final owner in owners.all) owner.key: owner},
       _mix = mix,
       super(const SettingsRecoveryState()) {
    for (final owner in owners.all) {
      _subscriptions.addAll([
        owner.failures.listen((outcome) => _onOwnerFailure(owner, outcome)),
        // A restart replay can resolve an owed value without Retry.
        owner.recovered.listen((_) => _report(OwnedRecovered(owner.key))),
      ]);
    }
    _subscriptions.add(mix.failures.listen(_onMixFailure));
  }

  final Map<OwnedSetting, SettingsOwner<Object, Object?>> _owners;
  final MixSettingsCoordinator _mix;
  final LogSink _log;
  final _subscriptions = <StreamSubscription<void>>[];

  void _onOwnerFailure(
    SettingsOwner<Object, Object?> owner,
    SettingOutcome outcome,
  ) {
    if (outcome.status == SettingStatus.superseded) return;
    _log.error(
      '${owner.key.name}: ${outcome.status.name} ${outcome.error ?? ''}',
    );
    _report(
      outcome.status == SettingStatus.recoveryRequired
          ? OwnedRecoveryRequired(owner.key)
          : OwnedRefused(owner.key, ready: owner.ready),
    );
  }

  void _onMixFailure(MixSettingsOutcome outcome) {
    if (outcome.status == MixSettingsStatus.superseded) return;
    _log.error('Mix settings: ${outcome.status.name} ${outcome.error ?? ''}');
    _report(
      outcome.status == MixSettingsStatus.recoveryRequired
          ? MixRecoveryRequired(stopped: _mix.stoppedForRecovery)
          : MixRefused(
              notSaved: outcome.status == MixSettingsStatus.storageFailed,
              recoveryRequired: _mix.recoveryRequired,
              overBudget: outcome.engineResult == EngineResult.capacity,
            ),
    );
  }

  void _report(SettingsRecoveryNotice notice) {
    if (isClosed) return;
    emit(SettingsRecoveryState(serial: state.serial + 1, notice: notice));
  }

  /// Retries [setting]'s recovery, and reports it recovered when the owner
  /// is ready after the attempt. The owner reads its state after the
  /// attempt, so a failure raised while it ran keeps the recovery.
  void retryOwned(OwnedSetting setting) {
    final owner = _owners[setting];
    if (owner == null) return;
    unawaited(
      owner.recover().then((outcome) {
        if (outcome.isOk && owner.ready) _report(OwnedRecovered(setting));
      }),
    );
  }

  /// Retries the mix's recovery, and reports it recovered when none stands
  /// after the attempt.
  void retryMix() {
    unawaited(
      _mix.recover().then((outcome) {
        if (outcome.isOk && !_mix.recoveryRequired) {
          _report(const MixRecovered());
        }
      }),
    );
  }

  @override
  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    return await super.close();
  }
}
