import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart' show LiveSample;
import 'package:audio_values/audio_values.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/ableton_effects.dart';
import 'package:instrument_repository/src/ableton_racks.dart';
import 'package:instrument_repository/src/models/ableton_parameter.dart';
import 'package:instrument_repository/src/models/instrument.dart';
import 'package:instrument_repository/src/models/instruments_state.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:instrument_repository/src/models/sound_library.dart';
import 'package:instrument_repository/src/models/working_copy.dart';
import 'package:instrument_repository/src/note_dispatcher.dart';
import 'package:instrument_repository/src/route_compiler.dart';
import 'package:instrument_repository/src/sample_warp.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;
import 'package:segno_engine/segno_engine.dart' as le show EngineResult;

/// Reads one of Live's wavetables by the name Live gives it (`Basic
/// Shapes`): whole frames of `kWavetableFrame` samples, or null when this
/// console does not hold it.
typedef WavetableReader = Future<Float32List?> Function(String name);

Future<Float32List?> _noWavetables(String name) async => null;

/// Reads one of the samples Live's presets play by its place in Live's Core
/// Library (`Samples/...`), or null when this console does not hold it.
typedef SampleReader = Future<LiveSample?> Function(String place);

Future<LiveSample?> _noSamples(String place) async => null;

/// A zone a sound plays, read: its settings in the engine's order, its
/// sample, and how the sample follows the tempo.
typedef _ReadZone = ({
  List<double> settings,
  LiveSample sample,
  InstrumentSampleWarp? warp,
});

/// What one engine slot was last given: a patch index and its three
/// parameters, a device, the saved sound its values come from and its
/// values in the engine's order (a draft's, or the saved ones), or neither
/// (silent).
typedef _SlotImage = ({
  int? patch,
  InstrumentDevice? device,
  AbletonSound? saved,
  List<double> values,
});

const _SlotImage _silent = (
  patch: null,
  device: null,
  saved: null,
  values: <double>[],
);

/// Owns the instruments' engine side: it drives every slot, parameter and
/// the routing table from the applied [InstrumentsWorkingCopy] plus the
/// runtime auditions and parameter drafts, and keeps the engine there.
///
/// Persistence is the caller's: the `instruments` settings family writes a
/// copy through its owner and calls [apply]. Nothing a refusal can lose is
/// dropped: a patch change or table the engine cannot take yet is retried on
/// the next snapshot, latest wins. The engine's synth epoch is the one reset
/// trigger: when it moves, auditions, drafts, held notes, latches and owed
/// releases end, and every slot and the table are sent again.
///
/// A device's sound (SEG-109) is sent whole when it is loaded: the device
/// with every parameter, from the preset its values came from. A later edit
/// of the same sound sends only the parameters that changed.
///
/// MIDI devices (plan D8): each device an instrument with MIDI enabled names
/// is attached to an engine input port while its capture is open, the same
/// capture the controls read. A capture that closes (the device went, or its
/// client closed) gives its port back and its instruments read
/// [InstrumentsState.disconnected]; one that opens again is attached again.
/// A new synth epoch attaches every port again.
class InstrumentRepository {
  /// Creates an [InstrumentRepository] over [engine], observing [snapshots]
  /// (the caller's engine poll) and the MIDI captures open in [midiCaptures].
  new({
    required AudioEngine engine,
    required Stream<EngineSnapshot> snapshots,
    required OpenMidiCaptures midiCaptures,
    WavetableReader wavetables = _noWavetables,
    SampleReader samples = _noSamples,
  }) : _engine = engine,
       _readWavetable = wavetables,
       _readSample = samples,
       _captures = midiCaptures {
    notes = NoteDispatcher(
      engine: engine,
      instruments: () => [
        ...workingCopy.instruments,
        if (_newAudition case (:final slot, :final sound))
          Instrument(id: newAuditionId, slot: slot, name: '', sound: sound),
      ],
      started: _noteStarted,
      holdsChanged: _onHoldsChanged,
    );
    _subscription = snapshots.listen(_onSnapshot);
    _captureChanges = midiCaptures.changes.listen((_) => _reconcile());
  }

  final AudioEngine _engine;
  final WavetableReader _readWavetable;
  final SampleReader _readSample;
  final OpenMidiCaptures _captures;
  late final StreamSubscription<EngineSnapshot> _subscription;
  late final StreamSubscription<void> _captureChanges;
  final _states = StreamController<InstrumentsState>.broadcast();
  final _monitorPeaks = StreamController<List<double>>.broadcast();
  final _holdChanges = StreamController<void>.broadcast();
  List<double> _lastMonitorPeaks = const [];
  InstrumentsState _state = const InstrumentsState();

  /// Plays the notes Dart owns: computer keys, touch keys, action tokens.
  late final NoteDispatcher notes;

  /// Fires when what controls hold through [notes] changes, whoever ended
  /// it: the control, a removed instrument, Cut all sound or a new synth
  /// epoch.
  Stream<void> get holdChanges => _holdChanges.stream;
  SynthCatalogue? _catalogue;

  /// The engine input port each device holds (device id to port).
  final _ports = <String, int>{};

  /// The devices [keepMidiInputs] keeps on a port.
  Set<String> _kept = const {};

  /// The capture generation each port was last attached with. The engine keeps
  /// its captures through a reconfigure, so a new synth epoch attaches nothing
  /// again: that would end the MIDI clock one of them carries.
  final _attached = <String, int>{};
  final _sent = List<_SlotImage?>.filled(kMaxInstruments, null);

  /// The wavetable each slot's oscillators were handed, by name ('' the
  /// built-in one), or asked for and still being read.
  final _tablesSent = List<List<String>>.generate(
    kMaxInstruments,
    (_) => ['', ''],
  );

  /// The responses each slot's effects were handed without.
  final List<Set<String>> _effectsMissing = List.generate(
    kMaxInstruments,
    (_) => <String>{},
  );

  /// The effects each slot was last given, null when they are to be sent
  /// again.
  final _effectsSent = List<List<AbletonEffect>?>.filled(
    kMaxInstruments,
    const [],
  );

  /// What memory had no room for: the zones of a slot's device, its rack, or
  /// its effects (no device). Each is sent again once there is room
  /// ([_retryRefused]).
  final _refused = <({int slot, InstrumentDevice? device}), _Refused>{};

  /// The bytes that what each slot was handed takes, by the same key as
  /// [_refused].
  final _taken = <({int slot, InstrumentDevice? device}), int>{};

  /// The one of [_refused] that is being sent again.
  ({({int slot, InstrumentDevice? device}) what, _Refused refused})? _retried;

  /// The devices whose pads play samples ([AudioEngine.setPadSamples]).
  static const Set<InstrumentDevice> _padDevices = {
    InstrumentDevice.impulse,
    InstrumentDevice.drumSampler,
  };

  /// The zones each slot's sample player and [_padDevices] were handed, or
  /// asked for and still being read; null when none were, or when they are to
  /// be sent again: the engine can still hold the ones before ([_taken]). It
  /// keeps each device's apart.
  final Map<InstrumentDevice, List<List<SampleZone>?>> _zonesSent = {
    for (final device in [InstrumentDevice.sampler, ..._padDevices])
      device: List.filled(kMaxInstruments, null),
  };

  /// The samples each slot's zones name that this console did not hold when
  /// they were sent: [retryMissingSamples] sends them again once one can be
  /// read.
  final Map<InstrumentDevice, List<Set<String>>> _zonesMissing = {
    for (final device in [InstrumentDevice.sampler, ..._padDevices])
      device: List.generate(kMaxInstruments, (_) => <String>{}),
  };

  /// The rack each slot was handed, or asked for and still being read; empty
  /// when it was handed none, and null when it is to be sent again.
  final _racksSent = List<List<RackPart>?>.filled(kMaxInstruments, const []);

  /// The samples and responses each slot's rack was handed without.
  final _racksMissing = List<Set<String>>.generate(
    kMaxInstruments,
    (_) => <String>{},
  );

  /// Samples read, by place, most recently used last.
  final _sampleCache = <String, LiveSample>{};

  var _disposed = false;

  /// Whether a session is being opened ([holdSounds]).
  var _soundsHeld = false;

  /// Whether a sound that stays and takes memory goes as well meanwhile
  /// ([letSoundsGo]).
  var _soundsGone = false;

  /// Wavetables read, by name, most recently used last.
  final _tableCache = <String, Float32List>{};
  List<InstrumentRoute>? _publishedRoutes;
  int _epoch = 0;

  /// The engine's count of Cut all sound at the last snapshot.
  int? _cuts;

  /// The slots a sustain contributor held at the last snapshot: a CC64 the
  /// engine took from a MIDI device as much as Dart's own.
  int _engineSustain = 0;

  /// [parametersOfDevice]'s answers: they never change for a build.
  final _deviceParameters = <String, List<AbletonParameter>>{};

  /// The engine's sounds.
  SynthCatalogue get _sounds => _catalogue ??= _engine.synthCatalogue();

  /// The default parameters of the engine's sound [soundId], or null when the
  /// engine has no such sound.
  List<double>? soundDefaults(String soundId) =>
      _sounds.byId(soundId)?.defaults;

  /// Every sound this build plays, in catalogue order.
  List<InstrumentSound> get sounds => [
    for (final patch in _sounds.patches)
      InstrumentSound(
        id: patch.id,
        family: SoundFamily.values[patch.family.index],
        defaults: patch.defaults,
      ),
  ];

  /// The three parameters of the sound [soundId], or empty when this build
  /// has no such sound.
  List<SoundParameter> parametersOf(String soundId) {
    final patch = _sounds.byId(soundId);
    if (patch == null) return const [];
    return [
      for (final p in _sounds.paramsOf(patch.family))
        SoundParameter(
          key: p.key,
          unit: SoundUnit.values[p.unit.index],
          atMin: p.atMin,
          atMax: p.atMax,
          exponential: p.exponential,
        ),
    ];
  }

  /// Whether this build plays [sound]: a patch it defines, or a device it
  /// has whose values are exactly that device's parameters.
  bool plays(Sound sound) => switch (sound) {
    PatchSound(:final id) => _sounds.byId(id) != null,
    AbletonSound(:final device) && final sound when isPlayableRack(device) =>
      _partsOf(sound) != null,
    final AbletonSound sound =>
      abletonDevices[sound.device]?.engineValues(sound) != null &&
          engineEffects(sound.effects) != null,
  };

  /// The parameters of Live device [device] (its element name, `Drift`) in
  /// the order the engine takes them, or empty when this build does not play
  /// it.
  List<AbletonParameter> parametersOfDevice(String device) {
    final table = abletonDevices[device];
    if (table == null) return const [];
    return _deviceParameters[device] ??= table.editable(
      _engine.instrumentDeviceDefaults(table.engine),
    );
  }

  /// Each instrument slot's live monitor peak, `0..1`, on every snapshot
  /// that changes one; zero while its Hear live is off or muted.
  Stream<List<double>> get monitorPeaks => _monitorPeaks.stream;

  /// The latest [monitorPeaks].
  List<double> get latestMonitorPeaks => _lastMonitorPeaks;

  /// Clears [id]'s audio failure and sends its slot to the engine again; a
  /// note that is then refused marks it again.
  void retryAudio(String id) {
    final instrument = workingCopy.byId(id);
    if (instrument == null) return;
    _sent[instrument.slot] = null;
    _state = _state.copyWith(audioFailed: {..._state.audioFailed}..remove(id));
    _reconcile();
  }

  /// What the engine answered a note start on [id]: a refusal while the
  /// sound is available is an audio failure, a start clears one.
  void _noteStarted(String id, le.EngineResult result) {
    final failed = switch (result) {
      le.EngineResult.ok => false,
      le.EngineResult.notRunning ||
      le.EngineResult.capacity ||
      le.EngineResult.noInstrument => !_state.unavailable.contains(id),
      _ => null,
    };
    // Its slot is only empty until the session has opened.
    if (_soundsHeld && (failed ?? false)) return;
    if (failed == null || failed == _state.audioFailed.contains(id)) return;
    _state = _state.copyWith(
      audioFailed: failed
          ? {..._state.audioFailed, id}
          : ({..._state.audioFailed}..remove(id)),
    );
    _reconcile();
  }

  /// The current state.
  InstrumentsState get state => _state;

  /// Every state change.
  Stream<InstrumentsState> get states => _states.stream;

  /// The applied definitions.
  InstrumentsWorkingCopy get workingCopy => _state.workingCopy;

  /// Has the keyboard play instrument [id]; the notes held on the one before
  /// go on until they are let go. False when [id] is none of
  /// [InstrumentsState.choices].
  bool choose(String id) {
    if (!_state.choices.any((i) => i.id == id)) return false;
    _state = _state.copyWith(chosenId: () => id);
    _reconcile();
    return true;
  }

  /// Has the keyboard play the first instrument: a session was opened.
  void chooseFirst() {
    _state = _state.copyWith(chosenId: () => null);
    _reconcile();
  }

  /// Has the keyboard play the instrument [step] places after the one it
  /// plays, round from the last to the first. False with nothing to change
  /// to.
  bool chooseBy(int step) {
    final choices = _state.choices;
    if (choices.length < 2) return false;
    final at = choices.indexOf(_state.chosen!);
    return choose(choices[(at + step) % choices.length].id);
  }

  /// Drives the engine from [next]. Returns [EngineResult.invalid] for a copy
  /// whose parameters are out of range (nothing changes); otherwise the copy
  /// is adopted and every slot and the table are reconciled, those the engine
  /// cannot take yet retried on later snapshots.
  EngineResult apply(InstrumentsWorkingCopy next) {
    // An audition or draft survives only while its instrument's saved sound
    // and parameters stay as they were: writing them commits or replaces it.
    bool unchanged(String id) {
      final before = workingCopy.byId(id);
      final after = next.byId(id);
      return before != null && after != null && before.sound == after.sound;
    }

    return _adopt(
      next,
      auditions: {
        for (final e in _state.auditions.entries)
          if (unchanged(e.key)) e.key: e.value,
      },
      drafts: {
        for (final e in _state.drafts.entries)
          if (unchanged(e.key)) e.key: e.value,
      },
      deviceDrafts: {
        for (final e in _state.deviceDrafts.entries)
          if (unchanged(e.key)) e.key: e.value,
      },
    );
  }

  /// Adopts [next], which differs from the working copy only in patch
  /// parameters a controller moved. Unlike [apply], it does not end what is
  /// being previewed: an audition stays, and a draft keeps the parameters it
  /// changed and takes the rest from [next]. Returns as [apply] does.
  EngineResult applyParams(InstrumentsWorkingCopy next) {
    List<double> rebased(String id, List<double> draft) {
      final before = workingCopy.byId(id)?.sound;
      final after = next.byId(id)?.sound;
      // A draft made on an audition is that sound's, not the saved one's.
      if (_state.auditions.containsKey(id) ||
          before is! PatchSound ||
          after is! PatchSound) {
        return draft;
      }
      return List.unmodifiable([
        for (final (p, value) in draft.indexed)
          if (value == before.params[p]) after.params[p] else value,
      ]);
    }

    return _adopt(
      next,
      auditions: _state.auditions,
      drafts: {
        for (final MapEntry(key: id, value: draft) in _state.drafts.entries)
          id: rebased(id, draft),
      },
      deviceDrafts: _state.deviceDrafts,
    );
  }

  EngineResult _adopt(
    InstrumentsWorkingCopy next, {
    required Map<String, Sound> auditions,
    required Map<String, List<double>> drafts,
    required Map<String, AbletonSound> deviceDrafts,
  }) {
    final valid = next.instruments.every(
      (i) => switch (i.sound) {
        PatchSound(:final params) =>
          params.length == kSynthFamilyParams &&
              params.every((v) => v >= 0 && v <= 100),
        AbletonSound(:final values) => values.values.every((v) => v.isFinite),
      },
    );
    if (!valid) return EngineResult.invalid;
    _state = _state.copyWith(
      workingCopy: next,
      unavailable: {
        for (final i in next.instruments)
          if (!plays(i.sound)) i.id,
      },
      auditions: auditions,
      drafts: drafts,
      deviceDrafts: deviceDrafts,
    );
    notes.letGoWhere((_, id) => next.byId(id) == null);
    _reconcile();
    return EngineResult.ok;
  }

  /// Sends the engine no sound until [releaseSounds], while a session opens
  /// (SEG-300): its loops go in first, and its sounds then take what memory is
  /// left. A slot that is given another sound meanwhile lets the one it has go;
  /// one that keeps its sound plays on.
  void holdSounds() => _soundsHeld = true;

  /// The bytes that the sounds the engine holds take.
  int get soundBytes => _taken.values.fold(0, (sum, bytes) => sum + bytes);

  /// Lets every sound that takes memory go until [releaseSounds], also those
  /// that stay, when the loops need it. Only after [holdSounds].
  void letSoundsGo() {
    if (!_soundsHeld || _soundsGone) return;
    _soundsGone = true;
    _reconcile();
  }

  /// Sends what [holdSounds] and [letSoundsGo] kept back.
  void releaseSounds() {
    if (!_soundsHeld) return;
    _soundsHeld = _soundsGone = false;
    _reconcile();
  }

  void _onHoldsChanged() {
    _reconcile();
    if (!_holdChanges.isClosed) _holdChanges.add(null);
  }

  /// Previews [sound] (a patch with its values, or a device sound) on
  /// instrument [id] without saving it; [cancelAudition] returns to the
  /// saved sound, and writing the definition commits it.
  /// [EngineResult.invalid] for an unknown instrument or a sound this build
  /// does not play ([plays]).
  EngineResult listen(String id, Sound sound) {
    if (workingCopy.byId(id) == null || !plays(sound)) {
      return EngineResult.invalid;
    }
    _runtime(auditions: {..._state.auditions, id: sound}, dropDraft: id);
    return EngineResult.ok;
  }

  /// The id [notes] play an unsaved new instrument by ([auditionNew]).
  static const String newAuditionId = '#new';

  /// The unsaved new instrument being auditioned, or null.
  ({int slot, Sound sound})? _newAudition;

  /// The slot [auditionNew] previews in, or null when nothing is previewed.
  int? get newAuditionSlot => _newAudition?.slot;

  /// Previews [sound] as a new instrument that is never saved: loaded in
  /// the first free slot (the one a preview already holds), played through
  /// [notes] as [newAuditionId], and gone with [discardNewAudition], or when
  /// a definition takes the slot. Returns the slot, or null for a sound this
  /// build does not play ([plays]) or no free slot.
  int? auditionNew(Sound sound) {
    if (!plays(sound)) return null;
    final slot = _newAudition?.slot ?? workingCopy.freeSlot;
    if (slot == null) return null;
    _newAudition = (slot: slot, sound: sound);
    _reconcile();
    return slot;
  }

  /// Ends the [auditionNew] preview: its slot is empty again.
  void discardNewAudition() {
    if (_newAudition == null) return;
    _newAudition = null;
    _reconcile();
  }

  /// Ends [id]'s audition: the saved sound plays again.
  void cancelAudition(String id) =>
      _runtime(auditions: {..._state.auditions}..remove(id), dropDraft: id);

  /// Sets [id]'s parameter [param] as a draft: audible at once, not saved
  /// until the definition is written. [EngineResult.invalid] for an unknown
  /// instrument or a value out of range.
  EngineResult setParamDraft(String id, int param, double value) {
    final current = _image(id);
    if (current == null ||
        current.patch == null ||
        param < 0 ||
        param >= kSynthFamilyParams ||
        !(value >= 0 && value <= 100)) {
      return EngineResult.invalid;
    }
    final params = List<double>.of(current.values)..[param] = value;
    _runtime(drafts: {..._state.drafts, id: List.unmodifiable(params)});
    return EngineResult.ok;
  }

  /// Sets parameter [name] of the device sound [id] plays to [value] as a
  /// draft, as [setDeviceParamDrafts] does.
  EngineResult setDeviceParamDraft(String id, String name, double value) =>
      setDeviceParamDrafts(id, {name: value});

  /// Sets the parameters [values] names of the device sound [id] plays as a
  /// draft: audible at once and together, not saved until the definition is
  /// written. Each value is kept within its parameter's range, and whole for
  /// a stepped one. [EngineResult.invalid], changing nothing, for an unknown
  /// instrument, one that plays no device sound this build plays or is
  /// auditioning a patch, a parameter the device does not offer, or a value
  /// that is not finite. An audition drops the draft, as it drops a patch's.
  EngineResult setDeviceParamDrafts(String id, Map<String, double> values) {
    final instrument = workingCopy.byId(id);
    final sound = _state.deviceDrafts[id] ?? instrument?.sound;
    if (sound is! AbletonSound ||
        !plays(sound) ||
        _state.auditions.containsKey(id)) {
      return EngineResult.invalid;
    }
    final settled = {
      for (final p in parametersOfDevice(sound.device))
        if (values[p.name] case final value? when value.isFinite)
          p.name: p.settle(value),
    };
    if (settled.length != values.length) return EngineResult.invalid;
    _state = _state.copyWith(
      deviceDrafts: {..._state.deviceDrafts, id: sound.withValues(settled)},
    );
    _reconcile();
    return EngineResult.ok;
  }

  /// Drops [id]'s parameter draft, a patch's or a device's: the saved values
  /// play again.
  void discardDraft(String id) {
    _state = _state.copyWith(
      deviceDrafts: {..._state.deviceDrafts}..remove(id),
    );
    _runtime(drafts: {..._state.drafts}..remove(id));
  }

  /// Stops observing snapshots and captures, and detaches every port this
  /// attached.
  Future<void> dispose() async {
    _disposed = true;
    await _captureChanges.cancel();
    _ports.values.forEach(_engine.detachMidiInput);
    _ports.clear();
    _attached.clear();
    await _subscription.cancel();
    await _states.close();
    await _monitorPeaks.close();
    await _holdChanges.close();
  }

  void _runtime({
    Map<String, Sound>? auditions,
    Map<String, List<double>>? drafts,
    String? dropDraft,
  }) {
    _state = _state.copyWith(
      auditions: auditions,
      drafts: {...drafts ?? _state.drafts}..remove(dropDraft),
      deviceDrafts: {..._state.deviceDrafts}..remove(dropDraft),
    );
    _reconcile();
  }

  /// What instrument [id]'s slot should play: the audition's sound, else
  /// the saved sound, either with its draft or its own values; silent for a
  /// sound this build does not play.
  _SlotImage? _image(String id) {
    final instrument = workingCopy.byId(id);
    if (instrument == null) return null;
    return _imageOf(
      _state.auditions[id] ?? instrument.sound,
      patchDraft: _state.drafts[id],
      // A device draft only ever drafts the saved device sound.
      deviceDraft: _state.auditions.containsKey(id)
          ? null
          : _state.deviceDrafts[id],
    );
  }

  /// What a slot playing [sound] is given: a patch with [patchDraft] or its
  /// own values, or a device with [deviceDraft]'s values or its own, loaded
  /// from [sound]; silent when this build does not play it.
  _SlotImage _imageOf(
    Sound sound, {
    List<double>? patchDraft,
    AbletonSound? deviceDraft,
  }) {
    switch (sound) {
      case PatchSound(:final id, :final params):
        final patch = _sounds.byId(id);
        if (patch == null) return _silent;
        return (
          patch: patch.index,
          device: null,
          saved: null,
          values: patchDraft ?? params,
        );
      case AbletonSound(:final device) && final rack
          when isPlayableRack(device):
        if (_partsOf(rack) == null) return _silent;
        return (
          patch: null,
          device: InstrumentDevice.rack,
          saved: rack,
          values: const [],
        );
      case final AbletonSound saved:
        final table = abletonDevices[saved.device];
        final values = table?.engineValues(deviceDraft ?? saved);
        if (table == null ||
            values == null ||
            engineEffects(saved.effects) == null) {
          return _silent;
        }
        return (
          patch: null,
          device: table.engine,
          saved: saved,
          values: values,
        );
    }
  }

  /// The parts each rack's sound was found to have, kept while the sound is:
  /// they are asked for on every snapshot.
  final _parts = Expando<({List<RackPart>? parts})>();

  List<RackPart>? _partsOf(AbletonSound rack) =>
      (_parts[rack] ??= (parts: rackPartsOf(rack))).parts;

  void _onSnapshot(EngineSnapshot snapshot) {
    final instruments = snapshot.instruments;
    if (instruments.synthEpoch != _epoch) {
      // The synth was re-initialised: nothing sent survives, and runtime
      // previews end with it.
      _epoch = instruments.synthEpoch;
      _sent.fillRange(0, kMaxInstruments, null);
      for (final tables in _tablesSent) {
        tables.fillRange(0, tables.length, '');
      }
      _effectsSent.fillRange(0, kMaxInstruments, const []);
      _refused.clear();
      _taken.clear();
      for (final sent in _zonesSent.values) {
        sent.fillRange(0, kMaxInstruments, null);
      }
      _racksSent.fillRange(0, kMaxInstruments, const []);
      for (final places in [
        for (final missing in _zonesMissing.values) ...missing,
        ..._effectsMissing,
        ..._racksMissing,
      ]) {
        places.clear();
      }
      _publishedRoutes = null;
      notes.reset();
      _state = _state.copyWith(
        auditions: const {},
        drafts: const {},
        deviceDrafts: const {},
      );
    }
    // Cut all sound ended every voice, so no control holds one on.
    if (_cuts case final before? when before != snapshot.tailResetRev) {
      notes.letGoWhere((_, _) => true);
    }
    _cuts = snapshot.tailResetRev;
    _engineSustain = instruments.sustainMask;
    _state = _state.copyWith(
      voices: {
        for (final i in workingCopy.instruments)
          i.id: instruments.voices[i.slot],
      },
    );
    if (!_listEquals(instruments.monitorPeaks, _lastMonitorPeaks)) {
      _lastMonitorPeaks = instruments.monitorPeaks;
      _monitorPeaks.add(instruments.monitorPeaks);
    }
    notes.retry();
    _retryRefused();
    _reconcile();
  }

  /// Sends what memory has room for by now. One at a time, since the room is
  /// there for one.
  void _retryRefused() {
    if (_soundsHeld) return;
    for (final MapEntry(key: what, value: refused)
        in _refused.entries.toList()) {
      refused.count();
      if (_retried != null || !refused.takeTurn()) continue;
      if (!_engine.instrumentSoundFits(refused.bytes)) continue;
      _refused.remove(what);
      _retried = (what: what, refused: refused);
      unawaited(refused.send().whenComplete(() => _retried = null));
    }
  }

  void _took(int slot, InstrumentDevice? device, int bytes) {
    final what = (slot: slot, device: device);
    if (bytes > 0) {
      _taken[what] = bytes;
    } else {
      _taken.remove(what);
    }
  }

  void _refuse(int slot, InstrumentDevice? device, _Refused refused) {
    // Room there was, and it was refused again: that is no matter of a moment.
    final what = (slot: slot, device: device);
    if (_retried case (what: final it, refused: final before) when it == what) {
      refused.waitLongerThan(before);
    }
    _refused[what] = refused;
  }

  /// Sends every slot and the table that differ from what the engine was
  /// last given. A slot or table the engine refuses for now stays unsent and
  /// is retried on the next snapshot; before the first configure (epoch 0)
  /// nothing is sent, the first epoch sends it all.
  void _reconcile() {
    if (_newAudition case (:final slot, sound: _)
        when workingCopy.bySlot(slot) != null) {
      _newAudition = null;
    }
    if (_epoch != 0) {
      for (var slot = 0; slot < kMaxInstruments; slot++) {
        final owner = workingCopy.bySlot(slot);
        final preview = _newAudition;
        _sendSlot(
          slot,
          owner != null
              ? _image(owner.id)!
              : preview != null && preview.slot == slot
              ? _imageOf(preview.sound)
              : _silent,
        );
      }
    }
    final attached = _attachPorts();
    final compiled = compileRoutes(
      workingCopy,
      attached,
      chosenId: _state.chosen?.id,
    );
    if (_epoch != 0 && !_listEquals(compiled.routes, _publishedRoutes)) {
      if (_engine.setInstrumentRoutes(compiled.routes).isOk) {
        _publishedRoutes = compiled.routes;
      }
    }
    final open = _captures.byDevice;
    final sustainedSlots = notes.sustainedSlots;
    final next = _state.copyWith(
      problems: [
        ...compiled.problems,
        for (final i in workingCopy.instruments)
          if (i.midi.enabled &&
              open.containsKey(i.midi.deviceId) &&
              !_ports.containsKey(i.midi.deviceId))
            RouteProblem(i.id, RouteProblemKind.noPort),
      ],
      sustained: {
        for (final i in workingCopy.instruments)
          if (sustainedSlots.contains(i.slot) ||
              (_engineSustain >> i.slot) & 1 == 1)
            i.id,
      },
      audioFailed: {
        for (final id in _state.audioFailed)
          if (workingCopy.byId(id) != null) id,
      },
      disconnected: {
        for (final i in workingCopy.instruments)
          if (i.midi.enabled &&
              i.midi.deviceId != null &&
              !open.containsKey(i.midi.deviceId))
            i.id,
      },
    );
    if (next != _lastEmitted) {
      _lastEmitted = next;
      _states.add(next);
    }
    _state = next;
  }

  InstrumentsState? _lastEmitted;

  /// Keeps an engine input port for each of [devices], whether or not an
  /// instrument plays from it, and also while it is away: the MIDI clock's
  /// source and the input MIDI Thru repeats. They share the ports with the
  /// instruments, as a capture can be on one port only.
  void keepMidiInputs(Set<String> devices) {
    _kept = {...devices};
    _reconcile();
  }

  /// The engine port [device] holds; null when it has none.
  int? midiPortOf(String device) => _ports[device];

  /// Gives each device of [_kept] and each open one an instrument plays from
  /// an engine port, and attaches its capture there; detaches the captures of
  /// devices that closed, and frees the ports nothing needs any more. Returns
  /// the ports attached now (device id to port). Attaching waits for the first
  /// epoch, as every other send does.
  ///
  /// A port the engine's current table still routes is not given to another
  /// device: until a table without it is taken, the new device's notes
  /// would play the old route's instrument. A device that finds no port
  /// gets one on a later pass, after that table is published.
  Map<String, int> _attachPorts() {
    final open = _captures.byDevice;
    final wanted = <String>{
      ..._kept,
      for (final i in workingCopy.instruments)
        if (i.midi.enabled && open.containsKey(i.midi.deviceId))
          i.midi.deviceId!,
    };
    for (final id in [..._ports.keys]) {
      // A closing capture is told here before its client closes it.
      if (_attached.containsKey(id) &&
          !(wanted.contains(id) && open.containsKey(id))) {
        _engine.detachMidiInput(_ports[id]!);
        _attached.remove(id);
      }
      if (!wanted.contains(id)) _ports.remove(id);
    }
    final busy = {
      ..._ports.values,
      for (final route in _publishedRoutes ?? const <InstrumentRoute>[])
        if (route.midiEnabled) ...[
          route.port,
          for (final remap in route.remaps) remap.port,
        ],
    };
    for (final id in wanted) {
      if (_ports.containsKey(id)) continue;
      var port = 0;
      while (busy.contains(port)) {
        port++;
      }
      if (port >= kMaxMidiPorts) break;
      _ports[id] = port;
      busy.add(port);
    }
    if (_epoch == 0) return const {};
    for (final MapEntry(key: id, value: port) in _ports.entries) {
      final capture = open[id];
      if (capture == null || _attached[id] == capture.generation) continue;
      if (_engine.attachMidiInput(capture.handle, port: port).isOk) {
        _attached[id] = capture.generation;
      }
    }
    return {
      for (final MapEntry(key: id, value: port) in _ports.entries)
        if (open[id] case final capture?
            when _attached[id] == capture.generation)
          id: port,
    };
  }

  /// Sends [wanted] to [slot]: nothing when the slot already plays those
  /// values; only the parameters that changed for a patch's, or for a
  /// draft of the saved device sound the slot was loaded with; else whole
  /// (every parameter with it): another patch or device, or another saved
  /// device sound, whatever its preset's name.
  void _sendSlot(int slot, _SlotImage wanted) {
    var want = wanted;
    if (_soundsHeld) {
      final sent = _sent[slot];
      final goes = _soundsGone && _taken.keys.any((what) => what.slot == slot);
      if (!goes &&
          sent != null &&
          sent.patch == want.patch &&
          sent.device == want.device &&
          sent.saved == want.saved) {
        return;
      }
      want = _silent;
    }
    if (want.device == InstrumentDevice.wavetable) {
      _sendTables(slot, want.saved?.wavetables ?? const []);
    }
    // A slot that plays another device lets its samples go.
    for (final device in _zonesSent.keys) {
      _sendZones(slot, device, want.device == device ? want.saved : null);
    }
    _sendRack(
      slot,
      want.device == InstrumentDevice.rack
          ? _partsOf(want.saved!)!
          : const <RackPart>[],
    );
    _sendEffects(slot, want.saved?.effects ?? const []);
    final sent = _sent[slot];
    final playing =
        sent != null && sent.patch == want.patch && sent.device == want.device;
    if (playing && _listEquals(sent.values, want.values)) {
      // A committed draft: the saved sound is now what the slot plays.
      _sent[slot] = want;
      return;
    }
    final same = playing && sent.saved == want.saved;
    if (!same || (want.patch == null && want.device == null)) {
      final device = want.device;
      final result = device != null
          ? _engine.setInstrumentDevice(
              slot: slot,
              device: device,
              values: want.values,
            )
          : _engine.setInstrument(
              slot: slot,
              patch: want.patch,
              params: want.patch == null ? null : want.values,
            );
      if (result.isOk) _sent[slot] = want;
      return;
    }
    if (want.device case final device?) {
      final changed = [
        for (var p = 0; p < want.values.length; p++)
          if (sent.values[p] != want.values[p]) p,
      ];
      final result = changed.length == 1
          ? _engine.setInstrumentDeviceParam(
              slot: slot,
              param: changed.single,
              value: want.values[changed.single],
            )
          : _engine.setInstrumentDeviceParams(
              slot: slot,
              device: device,
              values: want.values,
            );
      if (result.isOk) _sent[slot] = want;
      return;
    }
    var all = true;
    for (var p = 0; p < want.values.length; p++) {
      final value = want.values[p];
      if (sent.values[p] == value) continue;
      all &= _engine
          .setInstrumentParam(slot: slot, param: p, value: value)
          .isOk;
    }
    if (all) _sent[slot] = want;
  }

  /// Gives [slot] the effects its rack plays, once: whatever the slot plays
  /// passes them, so one that plays no rack has none.
  void _sendEffects(int slot, List<AbletonEffect> effects) {
    if (_listEquals(effects, _effectsSent[slot])) return;
    final values = engineEffects(effects);
    if (values == null) return;
    _effectsSent[slot] = effects;
    _refused.remove((slot: slot, device: null));
    if (effects.every((effect) => effect.samples.isEmpty)) {
      _handEffects(slot, effects, values, const {});
      return;
    }
    // Reading a file takes a while. What the slot plays now does not wait
    // for it in the effects of the sound before.
    if (!effects.every((e) => e.samples.every(_sampleCache.containsKey))) {
      final result = _engine.setInstrumentEffects(slot: slot, effects: values);
      _took(
        slot,
        null,
        result.isOk ? _engine.instrumentEffectsBytes(values) : 0,
      );
    }
    unawaited(_sendEffectsPlaying(slot, effects, values));
  }

  /// Hands [slot] its [effects] with the responses they play, once read. One
  /// this console does not hold is silent until it does
  /// ([retryMissingSamples]).
  Future<void> _sendEffectsPlaying(
    int slot,
    List<AbletonEffect> effects,
    List<InstrumentEffectValues> values,
  ) async {
    final missing = <String>{};
    final out = <InstrumentEffectValues>[];
    for (final (i, effect) in effects.indexed) {
      out.add(
        InstrumentEffectValues(
          values[i].effect,
          values[i].values,
          sound: await _readResponse(effect, missing),
        ),
      );
    }
    // Other effects were asked for meanwhile, or the engine started over.
    if (_disposed || !identical(_effectsSent[slot], effects)) return;
    if (_soundsHeld) {
      _effectsSent[slot] = null;
      return;
    }
    _handEffects(slot, effects, out, missing);
  }

  /// The response [effect] plays, or null when it plays none or this console
  /// does not hold it, which [missing] is then told.
  Future<InstrumentEffectSound?> _readResponse(
    AbletonEffect effect,
    Set<String> missing,
  ) async {
    final files = <LiveSample>[];
    for (final place in effect.samples) {
      final file = await _sample(place);
      file == null ? missing.add(place) : files.add(file);
    }
    return files.length < effect.samples.length ? null : _responseOf(files);
  }

  void _handEffects(
    int slot,
    List<AbletonEffect> effects,
    List<InstrumentEffectValues> values,
    Set<String> missing,
  ) {
    final result = _engine.setInstrumentEffects(slot: slot, effects: values);
    _took(slot, null, result.isOk ? _engine.instrumentEffectsBytes(values) : 0);
    if (result == le.EngineResult.capacity) {
      // The slot has none now.
      _refuse(
        slot,
        null,
        _Refused(
          _engine.instrumentEffectsBytes(values),
          send: () =>
              _sendEffectsPlaying(slot, effects, engineEffects(effects)!),
        ),
      );
    } else if (!result.isOk) {
      _effectsSent[slot] = null;
    }
    _effectsMissing[slot]
      ..clear()
      ..addAll(missing);
  }

  /// The impulse response [files] hold: the channels of each in turn, as long
  /// as the longest. Two files are the left input's and the right's, each in
  /// stereo. Null, which is silent, for none and for a number of channels
  /// that is no response.
  static InstrumentEffectSound? _responseOf(List<LiveSample> files) {
    if (files.isEmpty) return null;
    final frames = files.map((file) => file.frames).reduce(math.max);
    final channels = files.fold(0, (sum, file) => sum + file.channels);
    if (channels != 1 && channels != 2 && channels != 4) return null;
    final out = Float32List(frames * channels);
    var channel = 0;
    for (final file in files) {
      for (var c = 0; c < file.channels; c++, channel++) {
        final at = channel * frames;
        for (var i = 0; i < file.frames; i++) {
          final from = i * file.channels + c;
          out[at + i] = file.float32?[from] ?? file.int16![from] / 32768;
        }
      }
    }
    return InstrumentEffectSound(
      samples: out,
      channels: channels,
      sampleRate: files.first.sampleRate.round(),
    );
  }

  /// Hands [slot]'s two oscillators the wavetables [names] give, each once
  /// read; a name this console does not hold plays the built-in table.
  void _sendTables(int slot, List<String> names) {
    for (var osc = 0; osc < 2; osc++) {
      final name = osc < names.length ? names[osc] : '';
      if (_tablesSent[slot][osc] == name) continue;
      _tablesSent[slot][osc] = name;
      unawaited(_sendTable(slot, osc, name));
    }
  }

  Future<void> _sendTable(int slot, int osc, String name) async {
    final frames = name.isEmpty ? null : await _readTable(name);
    // Another table was asked for meanwhile, or the engine started over.
    if (_disposed || _tablesSent[slot][osc] != name) return;
    final result = _engine.setInstrumentWavetable(
      slot: slot,
      oscillator: osc,
      samples: frames ?? Float32List(0),
    );
    if (!result.isOk) _tablesSent[slot][osc] = '';
  }

  Future<Float32List?> _readTable(String name) async {
    if (_tableCache.remove(name) case final frames?) {
      return _tableCache[name] = frames;
    }
    Float32List? frames;
    try {
      frames = await _readWavetable(name);
    } on Object {
      frames = null;
    }
    if (frames != null &&
        (frames.isEmpty ||
            frames.length % kWavetableFrame != 0 ||
            frames.length > kWavetableFrame * kWavetableFramesMax)) {
      frames = null;
    }
    // One this console does not hold yet may be copied in later.
    if (frames == null) return null;
    _tableCache[name] = frames;
    while (_tableCache.length > _tableCacheSize) {
      _tableCache.remove(_tableCache.keys.first);
    }
    return frames;
  }

  /// How many wavetables are kept read: each is at most 1 MiB.
  static const _tableCacheSize = 16;

  /// Hands [device] of [slot] the zones [sound] plays, each sample once
  /// read; a zone whose sample this console does not hold is left out.
  void _sendZones(int slot, InstrumentDevice device, AbletonSound? sound) {
    final sentTo = _zonesSent[device]!;
    final zones = sound?.zones ?? const <SampleZone>[];
    final sent = sentTo[slot];
    final what = (slot: slot, device: device);
    if (sent == null
        ? zones.isEmpty && !_taken.containsKey(what)
        : _listEquals(sent, zones)) {
      return;
    }
    sentTo[slot] = zones;
    _refused.remove(what);
    unawaited(_sendZonesOf(slot, device, sound, zones));
  }

  Future<void> _sendZonesOf(
    int slot,
    InstrumentDevice device,
    AbletonSound? sound,
    List<SampleZone> zones,
  ) async {
    final sentTo = _zonesSent[device]!;
    final missing = <String>{};
    final read = sound == null
        ? const <_ReadZone>[]
        : await _readZones(sound, missing);
    // Other zones were asked for meanwhile, or the engine started over.
    if (_disposed || !identical(sentTo[slot], zones)) return;
    if (_soundsHeld && zones.isNotEmpty) {
      sentTo[slot] = null;
      return;
    }
    final pads = _padDevices.contains(device) ? _padSamplesOf(read) : null;
    final played = pads == null ? _zoneSamplesOf(read) : null;
    void handNone() => pads != null
        ? _engine.setPadSamples(slot: slot, device: device, samples: const [])
        : _engine.setInstrumentSamples(slot: slot, zones: const []);
    // Asked for as a whole, so that nothing is copied of what does not fit.
    final bytes = _bytesOf([
      for (final pad in pads ?? const <PadSample>[]) pad.int16 ?? pad.float32!,
      for (final zone in played ?? const <InstrumentSampleZone>[])
        zone.int16 ?? zone.float32!,
    ]);
    final fits = bytes == 0 || _engine.instrumentSoundFits(bytes);
    final result = !fits
        ? le.EngineResult.capacity
        : pads != null
        ? _engine.setPadSamples(slot: slot, device: device, samples: pads)
        : _engine.setInstrumentSamples(slot: slot, zones: played!);
    // Refused for anything else, the slot keeps the samples before.
    if (result.isOk || result == le.EngineResult.capacity) {
      _took(slot, device, result.isOk ? bytes : 0);
    }
    if (result == le.EngineResult.capacity) {
      // Frees what was copied.
      if (fits) handNone();
      _refuse(
        slot,
        device,
        _Refused(
          bytes,
          send: () => _sendZonesOf(slot, device, sound, zones),
          // The samples before do not play on in another sound.
          giveUp: handNone,
        ),
      );
    } else if (!result.isOk) {
      sentTo[slot] = null;
    }
    _zonesMissing[device]![slot]
      ..clear()
      ..addAll(missing);
  }

  /// The settings and sample of each zone [sound] plays, but for those this
  /// console does not hold, which [missing] is told.
  Future<List<_ReadZone>> _readZones(
    AbletonSound sound,
    Set<String> missing,
  ) async {
    final table = abletonDevices[sound.device];
    final read = <_ReadZone>[];
    // Each file once: the engine keeps one copy for the zones that play the
    // same sample, and a sound can be larger than [_sampleCacheBytes].
    final samples = <String, LiveSample?>{};
    for (final zone in sound.zones) {
      final settings = table?.zoneValues(zone);
      if (settings == null) continue;
      final sample = samples.containsKey(zone.place)
          ? samples[zone.place]
          : samples[zone.place] = await _sample(zone.place);
      if (sample == null) {
        missing.add(zone.place);
        continue;
      }
      read.add((
        settings: settings,
        sample: sample,
        warp: warpOf(zone, sample),
      ));
    }
    return read;
  }

  /// What the engine keeps of [samples]: each once.
  static int _bytesOf(List<TypedData> samples) =>
      (Set<TypedData>.identity()..addAll(samples)).fold(
        0,
        (sum, sample) => sum + sample.lengthInBytes,
      );

  static int _sizeOf(LiveSample sample) =>
      sample.int16?.lengthInBytes ?? sample.float32!.lengthInBytes;

  /// The pads [read] plays, without a sample the engine does not take: it
  /// refuses all of them for one.
  static List<PadSample> _padSamplesOf(List<_ReadZone> read) => [
    for (final (:settings, :sample, warp: _) in read)
      if (PadSample(
            pad: settings[0].toInt(),
            // The Drum Sampler's own settings say which part it plays.
            start: settings.length > 1 ? settings[1] : 0,
            end: settings.length > 2 ? settings[2] : 0,
            int16: sample.int16,
            float32: sample.float32,
            channels: sample.channels,
            sampleRate: sample.sampleRate.round(),
            markers: sample.markers,
          )
          case final pad when pad.isValid)
        pad,
  ];

  /// The zones [read] plays, as [_padSamplesOf].
  static List<InstrumentSampleZone> _zoneSamplesOf(List<_ReadZone> read) => [
    for (final (:settings, :sample, :warp) in read)
      if (InstrumentSampleZone(
            settings: settings,
            int16: sample.int16,
            float32: sample.float32,
            channels: sample.channels,
            sampleRate: sample.sampleRate,
            markers: sample.markers,
            warp: warp,
          )
          case final zone when zone.isValid)
        zone,
  ];

  /// Hands [slot] the rack of [parts] once what they play is read; what this
  /// console does not hold is silent until it does ([retryMissingSamples]).
  /// A slot that plays another device lets its rack go.
  void _sendRack(int slot, List<RackPart> parts) {
    final sent = _racksSent[slot];
    if (sent != null &&
        (identical(sent, parts) || (sent.isEmpty && parts.isEmpty))) {
      return;
    }
    _racksSent[slot] = parts;
    _refused.remove((slot: slot, device: InstrumentDevice.rack));
    unawaited(_sendRackPlaying(slot, parts));
  }

  Future<void> _sendRackPlaying(int slot, List<RackPart> parts) async {
    final missing = <String>{};
    final chains = <InstrumentRackChain>[];
    for (final part in parts) {
      final chain = part.loaded(await _readPart(part, missing));
      // Another rack was asked for meanwhile, or the engine started over.
      if (_disposed || !identical(_racksSent[slot], parts)) return;
      chains.add(chain!);
    }
    if (_soundsHeld && parts.isNotEmpty) {
      _racksSent[slot] = null;
      return;
    }
    // Asked for as a whole, so that nothing is copied of what does not fit.
    final bytes = _engine.instrumentRackBytes(chains);
    final fits = bytes == 0 || _engine.instrumentSoundFits(bytes);
    final result = fits
        ? _engine.setInstrumentRack(slot: slot, chains: chains)
        : le.EngineResult.capacity;
    _took(slot, InstrumentDevice.rack, result.isOk ? bytes : 0);
    // An empty rack frees what was copied, and the rack before stops.
    void handNone() => _engine.setInstrumentRack(slot: slot, chains: const []);
    if (result == le.EngineResult.notRunning) {
      _racksSent[slot] = null;
    } else if (!result.isOk) {
      if (fits) handNone();
      if (result == le.EngineResult.capacity) {
        _refuse(
          slot,
          InstrumentDevice.rack,
          _Refused(
            bytes,
            send: () => _sendRackPlaying(slot, parts),
            giveUp: handNone,
          ),
        );
      }
    }
    _racksMissing[slot]
      ..clear()
      ..addAll(missing);
  }

  /// Reads what [part] plays; [missing] is told what this console does not
  /// hold.
  Future<RackLoad> _readPart(RackPart part, Set<String> missing) async {
    final sound = part.chain?.sound;
    final read = sound == null
        ? const <_ReadZone>[]
        : await _readZones(sound, missing);
    final pads = _padDevices.contains(abletonDevices[sound?.device]?.engine);
    final tables = <Float32List>[];
    for (final name in sound?.wavetables ?? const <String>[]) {
      final frames = name.isEmpty ? null : await _readTable(name);
      tables.add(frames ?? Float32List(0));
    }
    final responses = <int, InstrumentEffectSound>{};
    for (final (i, effect) in part.effects.indexed) {
      final response = await _readResponse(effect, missing);
      if (response != null) responses[i] = response;
    }
    return RackLoad(
      zones: pads ? const [] : _zoneSamplesOf(read),
      pads: pads ? _padSamplesOf(read) : const [],
      wavetables: tables,
      responses: responses,
    );
  }

  /// Sends again the zones, rack or effects of each slot that was handed
  /// them without a sample ([_zonesMissing], [_effectsMissing],
  /// [_racksMissing]) that can now be read: after a
  /// drive's samples are copied in, say. A slot is sent nothing while its
  /// samples are still missing, since a new set fades the notes it is playing.
  Future<void> retryMissingSamples() async {
    var any = false;
    for (final (List<List<Object>?> sentTo, missing) in [
      for (final MapEntry(key: device, value: sent) in _zonesSent.entries)
        (sent, _zonesMissing[device]!),
      (_effectsSent, _effectsMissing),
      (_racksSent, _racksMissing),
    ]) {
      for (var slot = 0; slot < kMaxInstruments; slot++) {
        final places = missing[slot];
        if (places.isEmpty) continue;
        final sent = sentTo[slot];
        for (final place in [...places]) {
          if (await _sample(place) == null) continue;
          if (_disposed || !identical(sentTo[slot], sent)) break;
          places.clear();
          sentTo[slot] = null;
          any = true;
          break;
        }
      }
    }
    if (any && !_disposed) _reconcile();
  }

  Future<LiveSample?> _sample(String place) async {
    if (_sampleCache.remove(place) case final sample?) {
      return _sampleCache[place] = sample;
    }
    LiveSample? sample;
    try {
      sample = await _readSample(place);
    } on Object {
      sample = null;
    }
    // One this console does not hold yet may be copied in later
    // ([retryMissingSamples]).
    if (sample == null) return null;
    _sampleCache[place] = sample;
    var bytes = 0;
    for (final kept in _sampleCache.values) {
      bytes += _sizeOf(kept);
    }
    while (bytes > _sampleCacheBytes && _sampleCache.length > 1) {
      final oldest = _sampleCache.remove(_sampleCache.keys.first)!;
      bytes -= _sizeOf(oldest);
    }
    return sample;
  }

  /// How many bytes of samples are kept read; the engine holds its own copy
  /// of the ones it plays.
  static const int _sampleCacheBytes = 64 << 20;
}

bool _listEquals<T>(List<T> a, List<T>? b) {
  if (b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A sound that memory had no room for.
class _Refused {
  new(this.bytes, {required this.send, this.giveUp});

  /// What the engine keeps of it.
  final int bytes;

  /// Reads and sends it again.
  final Future<void> Function() send;

  /// Called once it does not fit for longer than a moment: lets go of what the
  /// slot played before.
  final void Function()? giveUp;

  /// For so many snapshots memory may only be on its way back: the engine lets
  /// go of a buffer a few blocks after it is replaced. As many follow for what
  /// [giveUp] lets go.
  static const _moment = 6;

  /// Then it waits for a track that is cleared, or for another sound that
  /// goes: a question about once a second.
  static const _second = 60;

  /// The longest wait between two questions.
  static const int _longest = 16 * _second;

  int _every = _second;

  /// The snapshots since it was refused.
  int _snapshots = 0;

  bool _isDue = false;

  /// For one that was refused again although there was room, as when reading
  /// its files takes that room: twice as long a wait as [before] had.
  void waitLongerThan(_Refused before) {
    giveUp?.call();
    _every = math.min(2 * before._every, _longest);
    _snapshots = 2 * _moment;
  }

  /// Counts a snapshot.
  void count() {
    if (++_snapshots == _moment + 1) giveUp?.call();
    _isDue |= _snapshots <= 2 * _moment || _snapshots % _every == 0;
  }

  /// Whether to ask for its room now, once for each time that it is due.
  bool takeTurn() {
    final due = _isDue;
    _isDue = false;
    return due;
  }
}
