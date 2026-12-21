import 'package:instrument_repository/src/models/instrument.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/segno_engine.dart';

/// A release the engine could not take yet: retried until accepted.
typedef _Owed = ({int token, int? sustainSlot});

/// What a control holds: notes by their token, or sustain on a slot.
typedef _Hold = ({String instrument, _Owed release});

/// Plays the notes Dart owns: computer keys, the touch keyboard and action
/// tokens. Each press gets an origin token the engine releases by; a chord
/// is one token. A release the engine's lane cannot take yet is kept and
/// retried on every snapshot, never dropped; a refused note-on is dropped
/// and its release is then a harmless no-op.
class NoteDispatcher {
  /// Creates a [NoteDispatcher] over [_engine]; [_instruments] reads the
  /// current definitions. Only the instrument repository makes one.
  @internal
  new({
    required this._engine,
    required this._instruments,
    this._started,
    this._holdsChanged,
  });

  final InstrumentHost _engine;
  final List<Instrument> Function() _instruments;

  /// Told what the engine answered each note start, by instrument id.
  final void Function(String id, EngineResult result)? _started;

  /// Told when what controls hold changes.
  final void Function()? _holdsChanged;
  int _lastToken = 0;
  final List<_Owed> _owed = [];
  final Map<String, List<int>> _keysDown = {};
  final Map<Object, _Hold> _holds = {};

  /// Releases waiting for room in the engine's release lane.
  int get owedReleases => _owed.length;

  /// The keys currently held, in press order.
  Iterable<String> get keysDown => _keysDown.keys;

  Instrument? _find(String id) {
    for (final i in _instruments()) {
      if (i.id == id) return i;
    }
    return null;
  }

  int _token() => _lastToken = _lastToken == 0x7fffffff ? 1 : _lastToken + 1;

  /// Starts [notes] on instrument [id] as one token (a chord when there are
  /// several, at most `kMaxChordNotes`) and returns it, or null for an
  /// unknown instrument.
  int? press(String id, List<int> notes, {int velocity = 100}) =>
      _press(id, notes, velocity: velocity)?.token;

  ({int token, EngineResult? result})? _press(
    String id,
    List<int> notes, {
    int velocity = 100,
  }) {
    final instrument = _find(id);
    if (instrument == null) return null;
    final token = _token();
    EngineResult? result;
    if (notes.length == 1) {
      result = _engine.instrumentNoteOn(
        slot: instrument.slot,
        origin: token,
        note: notes.single,
        velocity: velocity,
      );
    } else if (notes.isNotEmpty) {
      // one origin, one sounding note: a chord goes as one
      result = _engine.instrumentChordOn(
        slot: instrument.slot,
        origin: token,
        notes: notes.take(kMaxChordNotes).toList(growable: false),
        velocity: velocity,
      );
    }
    if (result != null) _started?.call(id, result);
    return (token: token, result: result);
  }

  /// Releases [token]'s notes on every instrument.
  void release(int token) => _settle((token: token, sustainSlot: null));

  /// Holds [notes] on instrument [id] for the control [key] until [letGo].
  /// Returns whether [key] holds afterwards: false for an unknown
  /// instrument or a note the engine refused. A [key] that already holds
  /// keeps what it holds.
  bool holdNotes(Object key, String id, List<int> notes) {
    if (_holds.containsKey(key)) return true;
    final pressed = _press(id, notes);
    if (pressed == null || !(pressed.result?.isOk ?? false)) return false;
    _hold(key, id, (token: pressed.token, sustainSlot: null));
    return true;
  }

  /// Holds sustain on instrument [id] for the control [key] until [letGo],
  /// one contributor among the engine's others. Returns as [holdNotes].
  bool holdSustain(Object key, String id) {
    if (_holds.containsKey(key)) return true;
    final instrument = _find(id);
    if (instrument == null) return false;
    final token = _token();
    final result = _engine.instrumentSustain(
      slot: instrument.slot,
      origin: token,
      on: true,
    );
    if (!result.isOk) return false;
    _hold(key, id, (token: token, sustainSlot: instrument.slot));
    return true;
  }

  void _hold(Object key, String id, _Owed release) {
    _holds[key] = (instrument: id, release: release);
    _holdsChanged?.call();
  }

  /// Whether the control [key] holds notes or sustain.
  bool isHeld(Object key) => _holds.containsKey(key);

  /// Ends what the control [key] holds, if anything.
  void letGo(Object key) => letGoWhere((held, _) => held == key);

  /// Ends every hold [test] accepts, given its control's key and its
  /// instrument's id.
  void letGoWhere(bool Function(Object key, String instrument) test) {
    final ended = [
      for (final MapEntry(:key, :value) in _holds.entries)
        if (test(key, value.instrument)) key,
    ];
    if (ended.isEmpty) return;
    for (final key in ended) {
      _settle(_holds.remove(key)!.release);
    }
    _holdsChanged?.call();
  }

  /// The slots a sustain contributor Dart owns holds.
  Set<int> get sustainedSlots => {
    for (final hold in _holds.values) ?hold.release.sustainSlot,
  };

  /// A computer key went down: every instrument whose keys are enabled and
  /// that maps [key] plays its notes. Repeats of a held key are ignored.
  void keyDown(String key) {
    final label = key.toUpperCase();
    if (_keysDown.containsKey(label)) return;
    final tokens = <int>[];
    for (final instrument in _instruments()) {
      if (!instrument.keys.enabled) continue;
      for (final mapping in instrument.keys.mappings) {
        if (mapping.key.toUpperCase() != label) continue;
        tokens.add(press(instrument.id, mapping.notes)!);
      }
    }
    if (tokens.isNotEmpty) _keysDown[label] = tokens;
  }

  /// A computer key went up: its notes end, whatever the mappings say now.
  void keyUp(String key) =>
      _keysDown.remove(key.toUpperCase())?.forEach(release);

  /// Focus left, the window deactivated or the app paused: every held key
  /// lets go.
  void releaseAllKeys() => _keysDown.keys.toList().forEach(keyUp);

  /// The instrument [key] would play, for the claim notice, or null.
  Instrument? keyOwner(String key) {
    final label = key.toUpperCase();
    for (final instrument in _instruments()) {
      if (instrument.keys.enabled &&
          instrument.keys.mappings.any((m) => m.key.toUpperCase() == label)) {
        return instrument;
      }
    }
    return null;
  }

  /// Retries every owed release, in order.
  void retry() {
    final owed = List.of(_owed);
    _owed.clear();
    owed.forEach(_settle);
  }

  /// The engine re-initialised its synth: everything held is gone there, so
  /// holds, held keys and owed releases are dropped here too.
  void reset() {
    _owed.clear();
    _keysDown.clear();
    if (_holds.isEmpty) return;
    _holds.clear();
    _holdsChanged?.call();
  }

  void _settle(_Owed owed) {
    final slot = owed.sustainSlot;
    final result = slot == null
        ? _engine.instrumentRelease(owed.token)
        : _engine.instrumentSustain(slot: slot, origin: owed.token, on: false);
    if (result == EngineResult.capacity) _owed.add(owed);
  }
}
