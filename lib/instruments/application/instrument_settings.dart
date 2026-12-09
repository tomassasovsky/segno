import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/instruments/application/instruments_family.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:settings_repository/settings_repository.dart';

/// Why [InstrumentSettings.remove] refused.
enum RemoveRefusal {
  /// No instrument has that id.
  unknown,

  /// A track is capturing (or about to capture) from the instrument.
  capturing,

  /// The instrument was removed, but its routes, level, pan or saved Hear
  /// live could not all be cleared (the mix refused or a save failed). Its
  /// label keeps the slot reserved while anything still names it.
  notCleared,
}

/// A new instrument's Hear live level (D9: On at 75 %, to outputs 1-2).
const double kNewInstrumentLevel = 0.75;

/// The instruments' edits (#1197): each computes the next working copy and
/// writes it through the `instruments` settings owner, which applies it to
/// the engine before it is stored. Auditions and parameter drafts stay on
/// [repository] and are never written until committed here.
///
/// An instrument plays into the looper's source space (#1197, D3): its
/// level, pan and routes are the looper's, written through the mix
/// coordinator like every live input's, and keyed by the instrument's
/// source.
class InstrumentSettings {
  /// Builds the owner over [looper]'s lifetime, [instruments] and
  /// [settings]' record. An instrument's live monitor is saved and forgotten
  /// through the FX persistence, the path every live monitor's is.
  /// [_mintId] gives each new instrument its identity.
  new({
    required LooperRepository looper,
    required InstrumentRepository instruments,
    required SettingsRepository settings,
    required this._mix,
    required this._fxPersistence,
    required LogSink log,
    this._mintId = SlotIds.mint,
  }) : _looper = looper,
       _settings = settings,
       repository = instruments,
       owner = SettingsOwner(
         log: log,
         repository: looper,
         family: InstrumentsFamily(
           instruments: instruments,
           settings: settings,
           looper: looper,
         ),
       );

  final LooperRepository _looper;
  final SettingsRepository _settings;
  final FxChainPersistence _fxPersistence;
  final MixSettingsCoordinator _mix;
  final String Function() _mintId;

  /// The engine side: auditions, drafts, notes and the state stream.
  final InstrumentRepository repository;

  /// The instruments transaction.
  final SettingsOwner<InstrumentsWorkingCopy, String?> owner;

  /// The owners in the registry's fixed order.
  List<SettingsOwner<Object, Object?>> get owners => [owner];

  /// The stored definitions.
  InstrumentsWorkingCopy get confirmed => owner.durable;

  /// Restores the stored definitions into the engine.
  Future<void> load() => owner.load();

  /// Adds an instrument named [name] playing [soundId] with its defaults in
  /// the first free slot, or says why it cannot. New instruments start with
  /// their MIDI and computer keys off, and Hear live On at 75 % to outputs
  /// 1-2 (D9), saved like every live monitor; `hearLive` says whether that
  /// took (null when no instrument was added). A removed instrument's label
  /// that nothing names any more ([LooperRepository.sourceNamed]) is dropped
  /// first, so its slot is free again; one still named keeps its slot.
  Future<
    ({AddRefusal? refusal, SettingOutcome? outcome, SettingOutcome? hearLive})
  >
  add({required String soundId, required String name}) async {
    final defaults = repository.soundDefaults(soundId);
    if (defaults == null) {
      return (
        refusal: null,
        outcome: const SettingOutcome(SettingStatus.rejected),
        hearLive: null,
      );
    }
    final id = _mintId();
    final probe = _withoutUnnamedLabels(owner.live)
        .add(id: id, name: name, soundId: soundId, params: defaults);
    if (probe.refusal != null) {
      return (refusal: probe.refusal, outcome: null, hearLive: null);
    }
    final outcome = await owner.update(
      (live) =>
          _withoutUnnamedLabels(live)
              .add(id: id, name: name, soundId: soundId, params: defaults)
              .copy ??
          live,
    );
    final source = confirmed.byId(id)?.source;
    if (!outcome.isOk || source == null) {
      return (refusal: null, outcome: outcome, hearLive: null);
    }
    return (refusal: null, outcome: outcome, hearLive: await _hearLive(source));
  }

  /// Starts [source]'s Hear live: the level first, so a refused level never
  /// leaves the monitor on at unity, then On to outputs 1-2, saved through
  /// the live monitors' persistence (the monitor owner follows the
  /// repository's announce).
  Future<SettingOutcome> _hearLive(int source) async {
    final level = await _mix.setMonitorVolume(
      input: source,
      volume: kNewInstrumentLevel,
    );
    if (!level.isOk) {
      return SettingOutcome(
        switch (level.status) {
          MixSettingsStatus.superseded => SettingStatus.superseded,
          MixSettingsStatus.recoveryRequired => SettingStatus.recoveryRequired,
          _ => SettingStatus.rejected,
        },
        engineResult: level.engineResult,
        error: level.error,
      );
    }
    _looper
      ..setMonitorOutput(input: source, mask: 0x3)
      ..setMonitorInputMode(input: source, mode: MonitorMode.on);
    try {
      await _fxPersistence.saveConfirmed(
        FxAddress(stage: FxStage.input, index: source),
        _settings,
      );
    } on Object catch (error) {
      return SettingOutcome(SettingStatus.rejected, error: error);
    }
    return const SettingOutcome(SettingStatus.applied);
  }

  /// [copy] without the removed instruments' labels nothing names any more.
  InstrumentsWorkingCopy _withoutUnnamedLabels(InstrumentsWorkingCopy copy) {
    var next = copy;
    for (final t in copy.tombstones) {
      if (!_looper.sourceNamed(kInstrumentSourceBase + t.slot)) {
        next = next.clearTombstone(t.slot);
      }
    }
    return next;
  }

  /// Renames [id].
  Future<SettingOutcome> rename(String id, String name) =>
      _edit(id, (i) => i.copyWith(name: name));

  /// Commits [soundId] for [id] with that sound's default parameters (the
  /// audition's Apply); the audition ends with the write.
  Future<SettingOutcome> chooseSound(String id, String soundId) {
    final defaults = repository.soundDefaults(soundId);
    if (defaults == null) {
      return Future.value(const SettingOutcome(SettingStatus.rejected));
    }
    return _edit(id, (i) => i.copyWith(soundId: soundId, params: defaults));
  }

  /// Writes [id]'s parameter draft, which ends with the write; without a
  /// draft nothing changes.
  Future<SettingOutcome> commitParams(String id) {
    final draft = repository.state.drafts[id];
    if (draft == null) {
      return Future.value(const SettingOutcome(SettingStatus.applied));
    }
    return _edit(id, (i) => i.copyWith(params: draft));
  }

  /// Sets [id]'s MIDI input.
  Future<SettingOutcome> setMidiInput(String id, MidiNoteInput midi) =>
      _edit(id, (i) => i.copyWith(midi: midi));

  /// Sets [id]'s computer keys.
  Future<SettingOutcome> setComputerKeys(String id, ComputerKeys keys) =>
      _edit(id, (i) => i.copyWith(keys: keys));

  /// Removes [id] (D7). Refused while a track captures from it (or waits
  /// to). The definitions are written first, with a label holding its name
  /// and slot, so a failed write leaves everything as it was. Then its
  /// level, pan and live monitor (in the engine and in settings) are
  /// forgotten and its routes cleared, except on tracks holding a take
  /// recorded from it ([LooperRepository.holdsMaterialFrom]), which keep the
  /// route. The label stays while anything still names the slot
  /// ([LooperRepository.sourceNamed]): a recording stays labelled and no
  /// later instrument takes the slot. If the routes, level, pan or saved
  /// Hear live cannot all be cleared, [RemoveRefusal.notCleared] says so.
  Future<({RemoveRefusal? refusal, SettingOutcome? outcome})> remove(
    String id,
  ) async {
    final instrument = owner.live.byId(id);
    if (instrument == null) {
      return (refusal: RemoveRefusal.unknown, outcome: null);
    }
    final source = instrument.source;
    for (final track in _looper.state.tracks) {
      final fed = track.lanes.any((lane) => lane.inputChannel == source);
      if (fed && (track.isCapturing || track.pendingLaunch != null)) {
        return (refusal: RemoveRefusal.capturing, outcome: null);
      }
    }
    final outcome = await owner.update(
      (live) => live.remove(id, keepLabel: true),
    );
    if (!outcome.isOk) return (refusal: null, outcome: outcome);
    final retired = await _mix.retireSource(source: source);
    _looper.retireSourceMonitor(source);
    var forgotten = true;
    try {
      await _fxPersistence.forgetMonitor(source, _settings);
    } on Object {
      forgotten = false;
    }
    if (!retired.isOk || !forgotten) {
      return (refusal: RemoveRefusal.notCleared, outcome: outcome);
    }
    if (!_looper.sourceNamed(source)) {
      // Nothing names the slot: its label is dropped now. A failed write
      // only leaves it until the next add drops it.
      await owner.update((live) => live.clearTombstone(instrument.slot));
    }
    return (refusal: null, outcome: outcome);
  }

  /// Ends the owner.
  Future<void> close() => owner.close();

  Future<SettingOutcome> _edit(
    String id,
    Instrument Function(Instrument current) change,
  ) => owner.update((live) {
    final current = live.byId(id);
    return current == null ? live : live.replace(change(current));
  });
}
