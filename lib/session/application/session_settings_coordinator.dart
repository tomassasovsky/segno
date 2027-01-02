import 'dart:async';

import 'package:instrument_repository/instrument_repository.dart'
    show InstrumentsWorkingCopy;
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/backing/application/session_backing.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/session/application/session_track_names.dart';
import 'package:segno/session/session_mapping.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// Coordinates session capture with the live settings transaction owners.
///
/// It borrows those owners; it does not retain a second durable settings cache.
class SessionSettingsCoordinator {
  /// Uses the same concrete application owners as UI and controller commands.
  new({
    required this._looper,
    required this._mix,
    required this._fx,
    required this._owners,
    required this._tempo,
    required this._playback,
    required this._record,
    required this._timing,
    required this._fade,
    this._backing,
    this._instruments,
    this._trackNames,
  });

  final LooperRepository _looper;
  final MixSettingsCoordinator _mix;
  final FxChainPersistence _fx;
  final SettingsOwners _owners;
  final TempoSettings _tempo;
  final PlaybackSettings _playback;
  final RecordSettings _record;
  final RecordTimingSettings _timing;
  final FadeSettings _fade;
  final SessionBackingPort? _backing;
  final InstrumentSettings? _instruments;
  final SessionTrackNamesPort? _trackNames;

  /// Excludes settings edits through capture and the caller's session I/O.
  /// All session operations acquire these gates in this one order.
  Future<T> runExclusive<T>(Future<T> Function() operation) =>
      _mix.runExclusive(
        () => _owners.runExclusive(() async {
          final end = Completer<void>();
          _trackNames?.holdRenames(end.future);
          try {
            return await operation();
          } finally {
            end.complete();
          }
        }),
      );

  /// Completes the exact accepted Session setup within the held scope: the
  /// registry's exclusion, which Fade's owner joins.
  Future<void> installFade(FadeDurations incoming) =>
      _fade.installSession(incoming);

  /// Stops the backing: Open and New session leave it stopped (#1200 D9).
  void stopBacking() => _backing?.stop();

  /// Installs a recalled Session's backing setup and click pan within the
  /// held scope (#1200 D9): the registry's exclusion, which their owners
  /// join.
  Future<void> installBacking(SessionBacking backing, double clickPan) async {
    _backingLetGo = null;
    await _backing?.install(backing, clickPan);
  }

  /// What the backing had loaded when [letMemoryGo] let it go.
  SessionBacking? _backingLetGo;

  /// The bytes that the sounds and the backing in the engine take.
  int get bytesToLetGo =>
      (_instruments?.repository.soundBytes ?? 0) + (_backing?.bytes ?? 0);

  /// Lets go of the sounds that stay as well, and of the backing, when the
  /// loops of a Session need their memory (SEG-300).
  void letMemoryGo() {
    _instruments?.repository.letSoundsGo();
    final backing = _backing;
    if (backing == null || backing.bytes == 0) return;
    _backingLetGo = backing.backing;
    backing.letGo();
  }

  /// Loads the backing that [letMemoryGo] let go again, when the Session did
  /// not open after all.
  Future<void> restoreBacking() async {
    final before = _backingLetGo;
    _backingLetGo = null;
    if (before != null) await _backing?.recall(before);
  }

  /// The instruments as they stand (#1197 D7): what a Save writes, and what
  /// a recall that fails before its rig is applied puts back.
  SessionInstruments get instruments => sessionInstrumentsOf(
    _instruments?.confirmed ?? const InstrumentsWorkingCopy(),
  );

  /// Installs a recalled Session's [instruments] within the held scope
  /// (#1197 D7): the registry's exclusion, which the instruments' owner
  /// joins. Slot by slot: a sound this build lacks leaves its slot silent
  /// with its definition and routes. A failed write leaves the instruments
  /// as they were and rethrows. Returns the names of the instruments that
  /// need a sound; none without instruments.
  Future<List<String>> installInstruments(SessionInstruments instruments) =>
      _instruments?.installSession(instrumentsFromSession(instruments)) ??
      Future.syncValue(const []);

  /// Keeps the sounds [installInstruments] installs from the engine until
  /// [releaseSounds], so that the loops of a Session get the memory first
  /// (SEG-300).
  void holdSounds() => _instruments?.repository.holdSounds();

  /// Sends the engine the sounds [holdSounds] and [letMemoryGo] kept back.
  void releaseSounds() => _instruments?.repository.releaseSounds();

  /// Has the keyboard play the first instrument of the Session just opened
  /// (SEG-308). Not part of [installInstruments], which also puts the
  /// previous ones back after a failed open: the keyboard then keeps the one
  /// it played.
  void playFirstInstrument() => _instruments?.repository.chooseFirst();

  /// Installs a Session's track [names] within the held scope (SEG-252). A
  /// failed write keeps them for this run and rethrows.
  Future<void> installTrackNames(Map<int, String> names) async {
    await _trackNames?.install(names);
  }

  /// Writes the track names shown now again (SEG-252), within the held scope.
  Future<void> saveTrackNames() async {
    await _trackNames?.save();
  }

  /// Settles accepted edits and captures their Released values together.
  /// Called inside [runExclusive]; [stillOwned] fences the session lifetime.
  Future<({SessionChains chains, SessionSettings settings})> capture({
    required bool Function() stillOwned,
  }) async {
    // Every owned family's pending receipt settled inside [runExclusive].
    // Save writes each durable requested value, also one owed after an
    // uncertain receipt: storage holds it and a restart or recall replays it.
    await _trackNames?.settle();
    if (!stillOwned()) throw StateError('session changed before save');
    await _looper.settleBounce();
    if (!_looper.mixSettingsSettled) {
      final result = await _looper.settleMixSettings();
      if (!result.isOk || !stillOwned()) {
        throw StateError('mix settings did not settle before session save');
      }
    }
    final result = await _mix.flush();
    if (!result.isOk || !stillOwned()) {
      throw StateError('mix edit did not settle before session save');
    }
    await _fx.settlePending();
    if (!stillOwned()) throw StateError('session changed before snapshot');
    return peek();
  }

  /// Whether [peek] holds every mix edit; [capture] waits for them first.
  bool get mixSettled => _mix.settled;

  /// What [capture] would return if nothing were pending, read at once:
  /// nothing is settled, waited for or kept from changing.
  ({SessionChains chains, SessionSettings settings}) peek() => (
    chains: chainsFromLooper(
      _looper,
      projection: _fx,
      mix: _mix.durableSnapshot,
    ),
    settings: _settings(_trackNames?.current() ?? const {}),
  );

  /// What a session from an older schema takes for the settings it never
  /// carried (see `SessionMigrationContext`): the player's accepted ones as
  /// they stand, without settling pending edits, and the track names the
  /// console kept, not those of the session that is open.
  Future<SessionSettings> forConversion() async =>
      _settings(await _trackNames?.loadConsole() ?? const {});

  SessionSettings _settings(Map<int, String> trackNames) => settingsFromLooper(
    _looper,
    mix: _mix.durableSnapshot,
    interfaceKnown: _mix.interfaceKnown,
    clickVolume: _tempo.clickVolumeOwner.durable,
    clickMode: _tempo.clickModeOwner.durable,
    recordStart: _tempo.recordStartOwner.durable,
    decay: _playback.decayOwner.durable,
    oneShot: _playback.oneShotOwner.durable,
    followTempo: _playback.followTempoOwner.durable,
    pitchMode: _playback.pitchModeOwner.durable,
    loopQuantize: _playback.loopQuantizeOwner.durable,
    recordLength: _record.durableRecordLengthSnapshot,
    recordTiming: _timing.durableRecordTimingSnapshot,
    fade: _fade.owner.durable,
    backing: _backing?.backing ?? const SessionBacking(),
    clickPan: _backing?.clickPan ?? 0,
    instruments: instruments,
    trackNames: trackNames,
  );
}
