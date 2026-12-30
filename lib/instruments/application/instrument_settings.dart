import 'dart:async';

import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/instruments/application/instruments_family.dart';
import 'package:segno/instruments/model/instrument_param.dart';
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

  /// The instrument was removed, but its routes, level, pan or Hear live
  /// could not all be cleared (the mix or the engine refused, or a save
  /// failed). Its label keeps the slot reserved, and the next add retries.
  notCleared,
}

/// The edit that drops a removed instrument's label, kept apart from the
/// player's edits so neither supersedes the other.
const Object _releaseLabel = #releaseLabel;

/// A failed recall could not put the previous instruments back (#1197 D7):
/// they are not the ones the restored mix routes and monitors.
class InstrumentsRecoveryException implements Exception {
  /// Wraps the failure that left them apart.
  const new(this.error);

  /// The failure.
  final Object error;

  @override
  String toString() => 'Instruments recovery required: $error';
}

/// A new instrument's Hear live level (D9: On at 75 %, to outputs 1-2).
const double kNewInstrumentLevel = 0.75;

/// How [InstrumentSettings.auditionNew] went.
enum NewAudition {
  /// The sound plays.
  playing,

  /// Every slot holds an instrument.
  full,

  /// The free slots hold removed instruments' recorded material.
  tombstoned,

  /// The sound is unknown or the engine refused it: nothing plays.
  refused,
}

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

  /// The slots being retired now; their labels are never released meanwhile.
  final Set<int> _retiring = {};

  /// The engine side: auditions, drafts, notes and the state stream.
  final InstrumentRepository repository;

  /// The instruments transaction.
  final SettingsOwner<InstrumentsWorkingCopy, String?> owner;

  /// The owners in the registry's fixed order.
  List<SettingsOwner<Object, Object?>> get owners => [owner];

  /// The stored definitions.
  InstrumentsWorkingCopy get confirmed => owner.durable;

  /// Restores the stored definitions into the engine, and reads the saved
  /// sounds.
  Future<void> load() async {
    await owner.load();
    await _loadSavedSounds();
  }

  final _savedSounds = StreamController<List<SavedSound>>.broadcast();
  List<SavedSound> _saved = const [];

  /// The sounds saved from the editor (Save as sound), oldest first.
  List<SavedSound> get savedSounds => _saved;

  /// [savedSounds] each time a sound is saved.
  Stream<List<SavedSound>> get savedSoundsChanges => _savedSounds.stream;

  Future<void> _loadSavedSounds() async {
    try {
      _saved = decodeSavedSounds(await _settings.loadSavedSounds());
    } on FormatException {
      // A record this build cannot read lists nothing; the next save
      // replaces it.
      _saved = const [];
    }
    _savedSounds.add(_saved);
  }

  /// The last [saveSound] still writing; the next one waits for it.
  Future<void> _saving = Future.value();

  /// Adds a copy of [sound] to the saved sounds as [name] (numbered when a
  /// saved sound has it), and stores the list. False when the write failed;
  /// the list is then as it was. Saves run one at a time, each from the
  /// list the one before left, so two quick saves keep both copies.
  Future<bool> saveSound({required String name, required AbletonSound sound}) {
    final saved = _saving.then((_) => _saveSound(name: name, sound: sound));
    // A save that throws does not stop the ones after it.
    _saving = saved.then<void>((_) {}, onError: (Object _) {});
    return saved;
  }

  Future<bool> _saveSound({
    required String name,
    required AbletonSound sound,
  }) async {
    final taken = {for (final s in _saved) s.name};
    var unique = name;
    for (var n = 2; taken.contains(unique); n++) {
      unique = '$name $n';
    }
    final next = List<SavedSound>.unmodifiable([
      ..._saved,
      SavedSound(
        id: _mintId(),
        name: unique,
        // The copy plays under its own name.
        sound: sound.named(unique),
      ),
    ]);
    try {
      await _settings.saveSavedSounds(encodeSavedSounds(next));
    } on Object {
      return false;
    }
    _saved = next;
    _savedSounds.add(next);
    return true;
  }

  /// Adds an instrument named [name] playing [soundId] with its defaults in
  /// the first free slot, or says why it cannot; [_addSound] says how.
  Future<
    ({AddRefusal? refusal, SettingOutcome? outcome, SettingOutcome? hearLive})
  >
  add({required String soundId, required String name}) {
    final defaults = repository.soundDefaults(soundId);
    if (defaults == null) return Future.syncValue(_addRejected);
    return _addSound(PatchSound(id: soundId, params: defaults), name);
  }

  /// Adds an instrument named [name] playing a Live device preset's [sound]
  /// (every value it holds) in the first free slot, as [add] does. Rejected
  /// when this build cannot play it ([InstrumentRepository.plays]). The
  /// instrument keeps the values, not the preset file.
  Future<
    ({AddRefusal? refusal, SettingOutcome? outcome, SettingOutcome? hearLive})
  >
  addAbletonPreset({required AbletonSound sound, required String name}) {
    if (!repository.plays(sound)) return Future.syncValue(_addRejected);
    return _addSound(sound, name);
  }

  static const ({
    AddRefusal? refusal,
    SettingOutcome? outcome,
    SettingOutcome? hearLive,
  })
  _addRejected = (
    refusal: null,
    outcome: SettingOutcome(SettingStatus.rejected),
    hearLive: null,
  );

  /// Adds an instrument named [name] playing [sound] in the first free
  /// slot, or says why it cannot. New instruments start with
  /// their MIDI and computer keys off, and Hear live On at 75 % to outputs
  /// 1-2 (D9), saved like every live monitor; `hearLive` says whether that
  /// took (null when no instrument was added). Every removed instrument's
  /// label is retired again first ([_retire], the retry after
  /// [RemoveRefusal.notCleared]); one that is then cleared and named by
  /// nothing is dropped, so its slot is free again.
  Future<
    ({AddRefusal? refusal, SettingOutcome? outcome, SettingOutcome? hearLive})
  >
  _addSound(Sound sound, String name) async {
    final id = _mintId();
    final released = <Tombstone>{};
    for (final label in owner.live.tombstones) {
      if (!_retiring.add(label.slot)) continue;
      try {
        if ((await _retire(label)).free) released.add(label);
      } finally {
        _retiring.remove(label.slot);
      }
    }
    InstrumentsWorkingCopy withNew(InstrumentsWorkingCopy live) {
      var next = live;
      for (final label in released) {
        next = _withoutLabel(next, label);
      }
      return next;
    }

    final probe = withNew(owner.live).add(id: id, name: name, sound: sound);
    if (probe.refusal != null) {
      return (refusal: probe.refusal, outcome: null, hearLive: null);
    }
    final outcome = await owner.update(
      (live) =>
          withNew(live).add(id: id, name: name, sound: sound).copy ?? live,
    );
    final source = confirmed.byId(id)?.source;
    if (!outcome.isOk || source == null) {
      return (refusal: null, outcome: outcome, hearLive: null);
    }
    return (refusal: null, outcome: outcome, hearLive: await _hearLive(source));
  }

  /// The source of the new instrument [auditionNew] plays, and the note it
  /// holds, while it plays.
  ({int source, int? token})? _audition;

  /// Whether [auditionNew]'s audition plays now.
  bool get auditioningNew => _audition != null;

  /// Auditions [sound] as a new instrument, saving nothing, holding [note]
  /// (when given)
  /// until [discardNewAudition]: the repository loads it in the first free
  /// slot ([InstrumentRepository.auditionNew]) and the looper opens that
  /// source's live monitor to outputs 1-2 in the engine alone
  /// ([LooperRepository.setAuditionMonitor]), so no monitor owner sees or
  /// saves it. The level stays the source's own (unity on a free slot), as
  /// it is the mix's and the mix saves what it is given. A refusal leaves
  /// nothing playing.
  NewAudition auditionNew(Sound sound, {int? note}) {
    discardNewAudition();
    final slot = repository.auditionNew(sound);
    if (slot == null) {
      if (!repository.plays(sound)) return NewAudition.refused;
      // The rule [add] answers with (`InstrumentsWorkingCopy.add`).
      return owner.live.tombstones.isEmpty
          ? NewAudition.full
          : NewAudition.tombstoned;
    }
    final source = kInstrumentSourceBase + slot;
    _audition = (source: source, token: null);
    if (!_looper.setAuditionMonitor(source, open: true).isOk) {
      discardNewAudition();
      return NewAudition.refused;
    }
    _audition = (
      source: source,
      token: note == null
          ? null
          : repository.notes.press(InstrumentRepository.newAuditionId, [note]),
    );
    return NewAudition.playing;
  }

  /// Ends [auditionNew]'s audition, if any: its note stops, the slot is
  /// empty, the engine's monitor for that source is what the looper holds
  /// for it again, and, while the slot is still free, any saved monitor
  /// for it is forgotten.
  void discardNewAudition() {
    final audition = _audition;
    if (audition == null) return;
    _audition = null;
    if (audition.token case final token?) repository.notes.release(token);
    repository.discardNewAudition();
    final source = audition.source;
    _looper.setAuditionMonitor(source, open: false);
    final slot = source - kInstrumentSourceBase;
    bool free() =>
        owner.live.bySlot(slot) == null &&
        !owner.live.tombstones.any((t) => t.slot == slot);
    if (free()) {
      unawaited(
        _fxPersistence.forgetMonitor(source, _settings, stillOwned: free),
      );
    }
  }

  /// Starts [source]'s Hear live from a clean monitor: the level first, so a
  /// refused level never leaves the monitor on at unity, then On to outputs
  /// 1-2, unmuted, with no effects, whatever was there before, saved through
  /// the live monitors' persistence (the monitor owner follows the
  /// repository's announce). Applied only when every step took and the save
  /// was written.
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
    final refused = [
      _looper.setMonitorEffects(
        input: source,
        effects: const [],
        chainEnabled: true,
      ),
      _looper.setMonitorMute(input: source, muted: false),
      _looper.setMonitorOutput(input: source, mask: 0x3),
      _looper.setMonitorInputMode(input: source, mode: MonitorMode.on),
    ].where((result) => !result.isOk).firstOrNull;
    if (refused != null) {
      return SettingOutcome(SettingStatus.rejected, engineResult: refused);
    }
    if (_fxPersistence.inputRestoreFailed) {
      // The saved monitors were never restored, so no monitor save is
      // written until a retry restores them.
      return const SettingOutcome(SettingStatus.rejected);
    }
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

  /// Retires the source of [label]'s slot (D7), each part only if it is not
  /// clear yet, so it can be run again: the mix's routes (except on tracks
  /// holding a take from it), level and pan; the engine's monitor; the
  /// saved monitor.
  /// `cleared` when every part is clear, `free` when nothing names the slot
  /// either ([LooperRepository.sourceNamed]) and its label may go. Each part
  /// runs only while the slot still holds [label]: a recalled Session can
  /// give the slot to one of its own instruments between the steps, and
  /// what that instrument has is not retired (nothing is left to clear).
  Future<({bool cleared, bool free})> _retire(Tombstone label) async {
    const gone = (cleared: true, free: false);
    final source = kInstrumentSourceBase + label.slot;
    var cleared = true;
    if (!_holds(label)) return gone;
    if (!_looper.sourceMixRetired(source)) {
      cleared = (await _mix.retireSource(source: source)).isOk;
    }
    if (!_holds(label)) return gone;
    if (_looper.hasMonitor(source)) {
      cleared &= _looper.retireSourceMonitor(source).isOk;
    }
    try {
      await _fxPersistence.forgetMonitor(
        source,
        _settings,
        stillOwned: () => _holds(label),
      );
    } on Object {
      cleared = false;
    }
    if (!_holds(label)) return gone;
    return (cleared: cleared, free: cleared && !_looper.sourceNamed(source));
  }

  /// Whether [label]'s slot still holds it and no instrument.
  bool _holds(Tombstone label) =>
      owner.live.tombstones.contains(label) &&
      owner.live.bySlot(label.slot) == null;

  /// [live] without [label], when its slot still holds it.
  static InstrumentsWorkingCopy _withoutLabel(
    InstrumentsWorkingCopy live,
    Tombstone label,
  ) => live.tombstones.contains(label) ? live.clearTombstone(label.slot) : live;

  /// Renames [id].
  Future<SettingOutcome> rename(String id, String name) =>
      _edit(id, (i) => i.copyWith(name: name));

  /// Commits [soundId] for [id] with that sound's default parameters (the
  /// audition's Apply); the audition ends with the write. When that comes,
  /// [replaces] hears the sound that [id] plays then, which an earlier write
  /// may have just set, and says whether to go on.
  Future<SettingOutcome> chooseSound(
    String id,
    String soundId, {
    bool Function(Sound current)? replaces,
  }) {
    final defaults = repository.soundDefaults(soundId);
    if (defaults == null) {
      return Future.syncValue(const SettingOutcome(SettingStatus.rejected));
    }
    return _edit(
      id,
      (i) => replaces?.call(i.sound) ?? true
          ? i.copyWith(
              sound: PatchSound(id: soundId, params: defaults),
            )
          : i,
    );
  }

  /// Puts back the [sound] that [id] played, with its parameters.
  Future<SettingOutcome> restoreSound(String id, PatchSound sound) =>
      _edit(id, (i) => i.copyWith(sound: sound));

  /// Commits a Live device preset's [sound] for [id]: every value it holds
  /// is applied. Rejected when this build cannot play it.
  Future<SettingOutcome> chooseAbletonPreset(String id, AbletonSound sound) {
    if (!repository.plays(sound)) {
      return Future.syncValue(const SettingOutcome(SettingStatus.rejected));
    }
    return _edit(id, (i) => i.copyWith(sound: sound));
  }

  /// Writes [id]'s parameter draft, a patch's parameters or a device's
  /// values, which ends with the write; without a draft nothing changes.
  /// A draft is only kept while the instrument plays the sound it was
  /// drafted on ([InstrumentRepository.apply]).
  Future<SettingOutcome> commitParams(String id) {
    final patch = repository.state.drafts[id];
    final values = repository.state.deviceDrafts[id];
    if (patch == null && values == null) {
      return Future.syncValue(const SettingOutcome(SettingStatus.applied));
    }
    final drafted = repository.workingCopy.byId(id)?.sound;
    return _edit(
      id,
      (i) => switch (i.sound) {
        // Only what the draft changed: a controller may have moved another
        // parameter since.
        PatchSound(:final id, :final params)
            when patch != null && drafted is PatchSound && drafted.id == id =>
          i.copyWith(
            sound: PatchSound(
              id: id,
              params: List.unmodifiable([
                for (final (p, value) in patch.indexed)
                  if (value == drafted.params[p]) params[p] else value,
              ]),
            ),
          ),
        AbletonSound(:final device, :final presetName)
            when values != null &&
                values.device == device &&
                values.presetName == presetName =>
          i.copyWith(sound: values),
        _ => i,
      },
    );
  }

  /// Drafts [id]'s device parameter [name] at [value], heard at once and
  /// written by [commitParams]; refused unless [id] plays a device that
  /// has that parameter ([InstrumentRepository.setDeviceParamDraft]).
  EngineResult setDeviceParam(String id, String name, double value) =>
      repository.setDeviceParamDraft(id, name, value);

  /// Drafts several device parameters of [id] together, as [setDeviceParam]
  /// does one ([InstrumentRepository.setDeviceParamDrafts]).
  EngineResult setDeviceParams(String id, Map<String, double> values) =>
      repository.setDeviceParamDrafts(id, values);

  /// The setting (0..100) of [at] as it plays, without drafts and auditions;
  /// null when its instrument is gone, plays a sound without that parameter,
  /// or the instruments cannot be edited now.
  double? paramOf(InstrumentParam at) =>
      owner.ready ? instrumentParamIn(repository, owner.live, at) : null;

  /// Sets [at] to [setting] (0..100) from a controller, fenced by the
  /// [lifetime] and [revision] it read. While a button holds [setting],
  /// [released] is what stays saved. Drafts and auditions go on.
  Future<SettingOutcome> setControllerParam(
    InstrumentParam at,
    double setting, {
    required SettingLifetime lifetime,
    required int revision,
    double? released,
  }) => owner.updateController(
    (live) => withInstrumentParam(repository, live, at, setting),
    address: at,
    edit: InstrumentsFamily.controllerEdit,
    lifetime: lifetime,
    revision: revision,
    released: released == null
        ? null
        : (held) => withInstrumentParam(repository, held, at, released),
  );

  /// Sets [id]'s MIDI input.
  Future<SettingOutcome> setMidiInput(String id, MidiNoteInput midi) =>
      _edit(id, (i) => i.copyWith(midi: midi));

  /// Sets [id]'s computer keys.
  Future<SettingOutcome> setComputerKeys(String id, ComputerKeys keys) =>
      _edit(id, (i) => i.copyWith(keys: keys));

  /// Sets the notes the shared action catalogue offers for [id]'s buttons.
  /// Assignments already made keep theirs.
  Future<SettingOutcome> setButtonNotes(String id, List<int> notes) =>
      _edit(id, (i) => i.copyWith(buttonNotes: List.unmodifiable(notes)));

  /// Removes [id] (D7). Refused while a track captures from it or waits to
  /// ([LooperRepository.sourceCapturing], checked again when the write is
  /// made). The definitions are written first, with a label holding its
  /// name and slot, so a failed write leaves everything as it was. Then the
  /// slot is retired ([_retire]): routes cleared except on tracks holding a
  /// take recorded from it, level, pan and Hear live forgotten. The label is
  /// dropped once nothing names the slot; until then a recording stays
  /// labelled and no later instrument takes the slot. If the slot cannot be
  /// fully retired, [RemoveRefusal.notCleared] says so and the next add
  /// retries.
  Future<({RemoveRefusal? refusal, SettingOutcome? outcome})> remove(
    String id,
  ) async {
    final instrument = owner.live.byId(id);
    if (instrument == null) {
      return (refusal: RemoveRefusal.unknown, outcome: null);
    }
    final slot = instrument.slot;
    if (_looper.sourceCapturing(instrument.source)) {
      return (refusal: RemoveRefusal.capturing, outcome: null);
    }
    _retiring.add(slot);
    try {
      var capturing = false;
      final outcome = await owner.update((live) {
        capturing = _looper.sourceCapturing(instrument.source);
        return capturing ? live : live.remove(id, keepLabel: true);
      });
      if (capturing) return (refusal: RemoveRefusal.capturing, outcome: null);
      if (!outcome.isOk) return (refusal: null, outcome: outcome);
      final retired = await _retire(
        Tombstone(slot: slot, name: instrument.name),
      );
      if (!retired.cleared) {
        return (refusal: RemoveRefusal.notCleared, outcome: outcome);
      }
      if (retired.free) {
        // A failed write leaves the label for the next add to drop.
        await owner.update(
          (live) =>
              _withoutLabel(live, Tombstone(slot: slot, name: instrument.name)),
          edit: _releaseLabel,
        );
      }
      return (refusal: null, outcome: outcome);
    } finally {
      _retiring.remove(slot);
    }
  }

  /// Installs a recalled Session's instruments (#1197 D7) inside the
  /// registry's Session exclusion: stored, then applied to the engine and
  /// reported to the looper as its sources, before the Session routes its
  /// lanes. Each slot stands on its own: a sound this build lacks leaves
  /// that slot silent with its definition and routes (D6), and a device that
  /// is not plugged in leaves it disconnected until it returns. A failed
  /// write, or a copy the engine refuses, restores what was stored, leaves
  /// the engine on the instruments it had, and throws; a record that cannot
  /// be put back is owed, and the owner asks for recovery. Returns the names
  /// of the instruments that need a sound.
  Future<List<String>> installSession(InstrumentsWorkingCopy copy) async {
    // The session may give the audition's slot to one of its instruments.
    discardNewAudition();
    await owner.installSession(copy);
    final unavailable = repository.state.unavailable;
    return [
      for (final i in confirmed.instruments)
        if (unavailable.contains(i.id)) i.name,
    ];
  }

  /// Ends the owner.
  Future<void> close() async {
    await _savedSounds.close();
    await owner.close();
  }

  Future<SettingOutcome> _edit(
    String id,
    Instrument Function(Instrument current) change,
  ) => owner.update((live) {
    final current = live.byId(id);
    return current == null ? live : live.replace(change(current));
  });
}
