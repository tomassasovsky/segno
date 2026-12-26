import 'dart:async';

import 'package:looper_repository/looper_repository.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/settings_families.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:settings_repository/settings_repository.dart';

/// Presents the Fade duration owner to the Fade surfaces and ControlCubit.
/// The transaction is the owner's; Fade has no native command.
///
/// A held controller value applies to the next gesture without becoming
/// durable: [live] carries it, while [confirmed], the stored and Session
/// image, keeps the controller's authored Released value.
class FadeSettings {
  /// Builds the owner over [repository]'s lifetime and [settings]' record.
  new({
    required LooperRepository repository,
    required SettingsRepository settings,
    required LogSink log,
    required this._blocked,
    required this._sessionBlocked,
  }) : owner = SettingsOwner(
         log: log,
         repository: repository,
         family: FadeFamily(settings: settings),
       );

  final bool Function() _blocked;
  final bool Function() _sessionBlocked;
  bool _closing = false;

  /// The Fade duration transaction.
  final SettingsOwner<FadeDurations, String?> owner;

  /// The owners in the registry's fixed order.
  List<SettingsOwner<Object, Object?>> get owners => [owner];

  /// Fires whenever the durations or their availability change.
  Stream<void> get changes => owner.changes;

  /// Whether Retry is needed before the durations can be read or edited.
  bool get needsRecovery => !owner.ready;

  /// Whether an edit is taken now: not while takes are locked or a Session is
  /// being saved or loaded.
  bool get editable => !_closing && !_blocked() && !_sessionBlocked();

  /// The durable durations: what is stored and what Session Save captures.
  FadeDurations get confirmed => owner.durable;

  /// What the next gesture uses: [confirmed] plus any temporary held
  /// controller value.
  FadeDurations get live => owner.live;

  /// Session and device identity; controller work captured before a change
  /// is superseded.
  SettingLifetime get lifetime => owner.lifetime;

  /// Ordinary intent revision of Default (null) or one track.
  int revision(int? channel) => owner.revisionOf(channel);

  /// Accepted ordinary edits of Default (null) or one track, and every time a
  /// change of unit settled (`superseded`), with the durations after them.
  Stream<({int? channel, FadeDurations durations, bool superseded})>
  get ordinaryChanges => owner.ordinaryChanges
      .where((change) => change.address != FadeFamily.unitAddress)
      .map(
        (change) => (
          channel: change.address as int?,
          durations: change.value,
          superseded: change.superseded,
        ),
      );

  /// Restores the stored record once; an unreadable record makes only Fade
  /// unavailable.
  Future<void> load() => owner.load();

  /// Counts Fade times in [unit] from now on. The console keeps it: a session
  /// changes the times and never the unit. A time a controller holds in the
  /// old unit is let go.
  Future<void> setUnit(FadeUnit unit) => _edit(
    FadeFamily.unitAddress,
    (live) => live.unit == unit ? null : owner.durable.withUnit(unit),
  );

  /// Changes Default, in the unit in use, for subsequent gestures, keeping
  /// Custom memberships.
  Future<void> setDefault(num value) =>
      _edit(null, (live) => live.withValue(null, value));

  /// Puts Default back to the unit's own: one pass, or four seconds.
  Future<void> resetDefault() =>
      _edit(null, (live) => live.withValue(null, live.unit.initial));

  /// Sets Custom, in the unit in use, or removes it to inherit Default.
  /// Equality stays Custom.
  Future<void> setOverride(int channel, num? value) =>
      _edit(channel, (live) => live.withValue(channel, value));

  /// Moves Default, or one track's effective time ([channel] non-null), by
  /// [steps] of the unit in use, within its range. Applied to the live value
  /// when the edit runs, so rapid steps queued behind a write each count.
  /// Stepping an inherited track time creates its override; an edge step is a
  /// no-op.
  Future<void> step({required int steps, int? channel}) =>
      _edit(channel, relative: true, (live) {
        final unit = live.unit;
        final current = live.stepOf(channel);
        final next = (current + steps).clamp(0, unit.steps - 1);
        return next == current ? null : live.withValue(channel, unit.at(next));
      });

  /// Accepts one controller value, in the unit in use, for Default ([channel]
  /// null) or a track, with an optional authored durable Released value.
  /// Completes false, without writing, once a Session, a device change, a
  /// change of unit or an ordinary edit of the same address replaced the
  /// captured [lifetime] or [revision].
  Future<bool> setControllerDuration(
    int? channel,
    num value, {
    required SettingLifetime lifetime,
    required int revision,
    num? released,
  }) async {
    if (_closing) return false;
    final outcome = await owner.updateController(
      (live) => live.withValue(channel, value),
      address: channel,
      lifetime: lifetime,
      revision: revision,
      released: released == null
          ? null
          : (held) => held.withValue(channel, released),
    );
    return outcome.isOk;
  }

  /// [edit] returns the durations with [address] changed, or null for no
  /// change.
  ///
  /// A [relative] edit is never replaced by a later one while it waits: each
  /// step counts.
  Future<void> _edit(
    Object? address,
    FadeDurations? Function(FadeDurations live) edit, {
    bool relative = false,
  }) async {
    if (_closing || _blocked()) {
      throw StateError('Fade duration edit is unavailable');
    }
    // An invalid duration or track is refused before it is queued.
    // Whether it changes anything is known only when it runs: an edit still
    // waiting may change what it finds.
    edit(owner.live);
    final outcome = await owner.update(
      edit,
      address: address,
      edit: relative ? Object() : null,
    );
    if (!outcome.isOk && outcome.status != SettingStatus.superseded) {
      throw StateError('Fade duration edit was not applied: ${outcome.status}');
    }
  }

  /// Retry; refused while a Session transition holds the durations.
  Future<bool> recover() async {
    if (_closing || _sessionBlocked()) return false;
    return (await owner.recover()).isOk;
  }

  /// Installs the accepted Session durations inside the registry's Session
  /// exclusion, in the unit the console is in.
  Future<void> installSession(FadeDurations incoming) =>
      owner.installSession(incoming.withUnit(owner.durable.unit));

  /// Lets admitted work finish, then disposes the owner.
  Future<void> close() {
    _closing = true;
    return owner.close();
  }
}
