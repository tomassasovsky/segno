import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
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

  /// The instrument's routes, level and pan could not be cleared (the mix
  /// refused or could not be saved); the instrument stays.
  routes,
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
  /// [settings]' record. [_mintId] gives each new instrument its identity.
  new({
    required LooperRepository looper,
    required InstrumentRepository instruments,
    required SettingsRepository settings,
    required this._mix,
    required LogSink log,
    this._mintId = SlotIds.mint,
  }) : _looper = looper,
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
  /// 1-2 (D9). A removed instrument's label no lane routes any more is
  /// dropped first, so its slot is free again; one a lane still routes keeps
  /// its slot.
  Future<({AddRefusal? refusal, SettingOutcome? outcome})> add({
    required String soundId,
    required String name,
  }) async {
    final defaults = repository.soundDefaults(soundId);
    if (defaults == null) {
      return (
        refusal: null,
        outcome: const SettingOutcome(SettingStatus.rejected),
      );
    }
    final id = _mintId();
    final probe = _withoutUnroutedLabels(owner.live)
        .add(id: id, name: name, soundId: soundId, params: defaults);
    if (probe.refusal != null) return (refusal: probe.refusal, outcome: null);
    final outcome = await owner.update(
      (live) =>
          _withoutUnroutedLabels(live)
              .add(id: id, name: name, soundId: soundId, params: defaults)
              .copy ??
          live,
    );
    final source = confirmed.byId(id)?.source;
    if (outcome.isOk && source != null) {
      _looper
        ..setMonitorOutput(input: source, mask: 0x3)
        ..setMonitorInputMode(input: source, mode: MonitorMode.on);
      await _mix.setMonitorVolume(input: source, volume: kNewInstrumentLevel);
    }
    return (refusal: null, outcome: outcome);
  }

  /// [copy] without the removed instruments' labels that no lane routes any
  /// more.
  InstrumentsWorkingCopy _withoutUnroutedLabels(InstrumentsWorkingCopy copy) {
    final routed = _looper.mixSettingsSnapshot.laneInputs.values.toSet();
    var next = copy;
    for (final t in copy.tombstones) {
      if (!routed.contains(kInstrumentSourceBase + t.slot)) {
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
  /// to). Its level, pan and live monitor are forgotten and its routes are
  /// cleared, except on tracks whose lanes hold material from it: those keep
  /// the route, and a tombstone keeps its name and slot so the recording
  /// stays labelled and no later instrument takes the slot. When the routes
  /// cannot be cleared, the instrument stays.
  Future<({RemoveRefusal? refusal, SettingOutcome? outcome})> remove(
    String id,
  ) async {
    final instrument = owner.live.byId(id);
    if (instrument == null) {
      return (refusal: RemoveRefusal.unknown, outcome: null);
    }
    final source = instrument.source;
    var material = false;
    for (final track in _looper.state.tracks) {
      final fed = track.lanes.any((lane) => lane.inputChannel == source);
      if (!fed) continue;
      if (track.isCapturing || track.pendingLaunch != null) {
        return (refusal: RemoveRefusal.capturing, outcome: null);
      }
      material |= track.lanes.any(
        (lane) => lane.inputChannel == source && lane.hasContent,
      );
    }
    final retired = await _mix.retireSource(source: source);
    if (!retired.isOk) return (refusal: RemoveRefusal.routes, outcome: null);
    _looper.retireSourceMonitor(source);
    final outcome = await owner.update(
      (live) => live.remove(id, keepLabel: material),
    );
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
