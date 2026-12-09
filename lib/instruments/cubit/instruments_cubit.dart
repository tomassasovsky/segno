import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/instruments_page_state.dart';
import 'package:segno/looper/model/owned_setting.dart';

export 'package:segno/instruments/cubit/instruments_page_state.dart';

/// The note Listen holds while auditioning a sound: C1 on a kit (the kick),
/// else C3 (D11).
int auditionNote(InstrumentSound? sound) => sound?.isDrums ?? false ? 36 : 60;

/// The Instruments page (#1197 Part 7a): the strip, the selected
/// instrument's sound card, the sound dialog with Listen, and the touch
/// keyboard.
///
/// Definitions change through [InstrumentSettings], which saves them; drafts,
/// auditions and notes go to its repository, which never saves them.
class InstrumentsCubit extends Cubit<InstrumentsPageState> {
  /// Creates an [InstrumentsCubit].
  new({
    required InstrumentSettings settings,
    required MidiDeviceRepository midi,
  }) : _settings = settings,
       _instruments = settings.repository,
       super(_initial(settings.repository, midi.connection)) {
    _subscriptions.addAll([
      _instruments.states.listen(_onRuntime),
      midi.connections.listen(_onMidi),
    ]);
  }

  static InstrumentsPageState _initial(
    InstrumentRepository repository,
    MidiConnection midi,
  ) {
    final sounds = repository.sounds;
    return InstrumentsPageState(
      runtime: repository.state,
      library: [
        for (final family in SoundFamily.values)
          if (sounds.any((s) => s.family == family))
            SoundGroup(
              family: family,
              sounds: [
                for (final s in sounds)
                  if (s.family == family) s,
              ],
            ),
      ],
      parameters: {for (final s in sounds) s.id: repository.parametersOf(s.id)},
      deviceNames: _names(midi),
    );
  }

  static Map<String, String> _names(MidiConnection midi) => {
    for (final d in midi.devices) d.id: d.name,
    ...midi.names,
  };

  final InstrumentSettings _settings;
  final InstrumentRepository _instruments;
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// Touch notes sounding, by pointer: the note's token.
  final _tokens = <int, int>{};

  /// The Listen note's token.
  int? _auditionToken;

  void _onRuntime(InstrumentsState runtime) {
    if (isClosed) return;
    emit(state.copyWith(runtime: runtime));
  }

  void _onMidi(MidiConnection midi) {
    if (isClosed) return;
    emit(state.copyWith(deviceNames: _names(midi)));
  }

  void _tell(InstrumentsNotice notice) {
    if (!isClosed) emit(state.copyWith(notice: notice));
  }

  void _told(SettingOutcome outcome) {
    if (!outcome.isOk && outcome.status != SettingStatus.superseded) {
      _tell(InstrumentsNotice.saveFailed);
    }
  }

  /// Shows instrument [id] on the card.
  void select(String id) {
    if (state.dialog != null) return;
    _releaseAll();
    emit(state.copyWith(selectedId: () => id));
  }

  // ---- the sound dialog ----

  /// Opens the sound dialog to add an instrument, on Electric keys (the
  /// reference's default).
  void openAdd() {
    if (state.dialog != null) return;
    _releaseAll();
    final keys = state.sound('keys') ?? _firstSound;
    if (keys == null) return;
    emit(
      state.copyWith(
        dialog: () => SoundDialog(family: keys.family, choice: keys.id),
      ),
    );
  }

  /// Opens the sound dialog for the selected instrument, on its sound; an
  /// instrument whose sound this build lacks opens with nothing picked.
  void openChooseSound() {
    final instrument = state.selected;
    if (state.dialog != null || instrument == null) return;
    _releaseAll();
    final sound = state.sound(instrument.soundId);
    final family = sound?.family ?? state.library.first.family;
    emit(
      state.copyWith(
        dialog: () => SoundDialog(
          targetId: instrument.id,
          family: family,
          choice: sound?.id,
        ),
      ),
    );
  }

  InstrumentSound? get _firstSound =>
      state.library.isEmpty ? null : state.library.first.sounds.first;

  /// Shows [family]'s sounds and picks its first (the reference's choice).
  void pickFamily(SoundFamily family) {
    final dialog = state.dialog;
    if (dialog == null || dialog.family == family) return;
    final group = state.library.where((g) => g.family == family).firstOrNull;
    if (group == null) return;
    _stopListening();
    emit(
      state.copyWith(
        dialog: () => state.dialog!.copyWith(
          family: family,
          choice: () => group.sounds.first.id,
        ),
      ),
    );
  }

  /// Picks [soundId]. Picking only picks: Listen auditions it.
  void pickSound(String soundId) {
    final dialog = state.dialog;
    if (dialog == null || dialog.choice == soundId) return;
    _stopListening();
    emit(
      state.copyWith(
        dialog: () => state.dialog!.copyWith(choice: () => soundId),
      ),
    );
  }

  /// Starts or stops the audition of the picked sound: the sound plays on
  /// the instrument (unsaved) and holds [auditionNote] until stopped. While
  /// adding there is no instrument yet, so the first Listen adds one named
  /// [name] (Cancel removes it again).
  Future<void> toggleListen({required String name}) async {
    final dialog = state.dialog;
    final choice = dialog?.choice;
    if (dialog == null || choice == null) return;
    if (dialog.listening) {
      _stopListening();
      emit(
        state.copyWith(dialog: () => state.dialog?.copyWith(listening: false)),
      );
      return;
    }
    var id = dialog.auditionId;
    if (id == null) {
      id = await _add(choice, name);
      if (id == null || state.dialog == null) return;
      emit(
        state.copyWith(
          dialog: () => state.dialog!.copyWith(provisionalId: () => id),
        ),
      );
    }
    final current = state.dialog;
    if (current == null || current.choice != choice) return;
    _instruments.listen(id, choice);
    _auditionToken = _instruments.notes.press(id, [
      auditionNote(state.sound(choice)),
    ]);
    emit(state.copyWith(dialog: () => current.copyWith(listening: true)));
  }

  /// Adds an instrument playing [soundId] named [name] (numbered when the
  /// name is taken) and returns its id, or tells why it could not.
  Future<String?> _add(String soundId, String name) async {
    final before = {for (final i in _settings.confirmed.instruments) i.id};
    final added = await _settings.add(soundId: soundId, name: _unique(name));
    if (isClosed) return null;
    if (added.refusal != null) {
      _tell(
        added.refusal == AddRefusal.full
            ? InstrumentsNotice.full
            : InstrumentsNotice.tombstoned,
      );
      return null;
    }
    final outcome = added.outcome;
    if (outcome != null) _told(outcome);
    for (final i in _settings.confirmed.instruments) {
      if (!before.contains(i.id)) return i.id;
    }
    return null;
  }

  void _stopListening() {
    final token = _auditionToken;
    if (token != null) _instruments.notes.release(token);
    _auditionToken = null;
    final id = state.dialog?.auditionId;
    if (id != null && _instruments.state.auditions.containsKey(id)) {
      _instruments.cancelAudition(id);
    }
    final dialog = state.dialog;
    if (dialog != null && dialog.listening) {
      emit(state.copyWith(dialog: () => dialog.copyWith(listening: false)));
    }
  }

  /// Closes the dialog with nothing changed: the audition ends, the saved
  /// sound plays again, and an instrument Listen added is removed.
  Future<void> cancelDialog() async {
    final dialog = state.dialog;
    if (dialog == null) return;
    _stopListening();
    emit(state.copyWith(dialog: () => null));
    final provisional = dialog.provisionalId;
    if (provisional != null) await _settings.remove(provisional);
  }

  /// Adds an instrument named [name] playing the picked sound, or gives the
  /// selected instrument the picked sound with its defaults.
  Future<void> confirmDialog({required String name}) async {
    final dialog = state.dialog;
    final choice = dialog?.choice;
    if (dialog == null || choice == null) return;
    _stopListening();
    emit(state.copyWith(dialog: () => null));
    final target = dialog.targetId ?? dialog.provisionalId;
    if (target == null) {
      final id = await _add(choice, name);
      if (id != null && !isClosed) emit(state.copyWith(selectedId: () => id));
      return;
    }
    final instrument = _settings.confirmed.byId(target);
    if (instrument == null) return;
    if (dialog.adding) {
      // The instrument Listen added keeps its place; it takes the pick
      // and the pick's name if the player listened to another first.
      if (instrument.soundId != choice) {
        _told(await _settings.chooseSound(target, choice));
        _told(await _settings.rename(target, _unique(name, except: target)));
      }
      if (!isClosed) emit(state.copyWith(selectedId: () => target));
      return;
    }
    if (instrument.soundId == choice &&
        !state.runtime.unavailable.contains(target)) {
      return;
    }
    _told(await _settings.chooseSound(target, choice));
  }

  /// [base], or [base] with the next free number when another instrument
  /// has that name.
  String _unique(String base, {String? except}) {
    final taken = {
      for (final i in state.runtime.workingCopy.instruments)
        if (i.id != except) i.name,
    };
    if (!taken.contains(base)) return base;
    for (var n = 2; ; n++) {
      final candidate = '$base $n';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  // ---- the selected instrument ----

  /// Renames the selected instrument.
  Future<void> rename(String name) async {
    final instrument = state.selected;
    final trimmed = name.trim();
    if (instrument == null || trimmed.isEmpty || trimmed == instrument.name) {
      return;
    }
    _told(await _settings.rename(instrument.id, trimmed));
  }

  /// Removes the selected instrument, or says why it cannot.
  Future<void> remove() async {
    final instrument = state.selected;
    if (instrument == null) return;
    _releaseAll();
    final result = await _settings.remove(instrument.id);
    if (isClosed) return;
    switch (result.refusal) {
      case RemoveRefusal.capturing:
        _tell(InstrumentsNotice.capturing);
        return;
      case RemoveRefusal.notCleared:
        _tell(InstrumentsNotice.notCleared);
      case RemoveRefusal.unknown:
        return;
      case null:
        final outcome = result.outcome;
        if (outcome != null && !outcome.isOk) {
          _told(outcome);
          return;
        }
        if (_settings.confirmed.tombstones.any(
          (t) => t.slot == instrument.slot,
        )) {
          _tell(InstrumentsNotice.removedKeepsLabel);
        }
    }
    final rest = state.instruments;
    emit(state.copyWith(selectedId: () => rest.isEmpty ? null : rest.first.id));
  }

  /// Sets the selected instrument's parameter [index] to [value] (0..100)
  /// as a draft: audible, not saved until [commitParams].
  void setParam(int index, double value) {
    final instrument = state.selected;
    if (instrument == null) return;
    _instruments.setParamDraft(instrument.id, index, value.clamp(0, 100));
  }

  /// Saves the selected instrument's parameter draft.
  Future<void> commitParams() async {
    final instrument = state.selected;
    if (instrument == null) return;
    _told(await _settings.commitParams(instrument.id));
  }

  /// Returns parameter [index] to the sound's default and saves it.
  Future<void> resetParam(int index) async {
    final instrument = state.selected;
    final defaults = instrument == null
        ? null
        : state.sound(instrument.soundId)?.defaults;
    if (instrument == null || defaults == null) return;
    setParam(index, defaults[index]);
    await commitParams();
  }

  /// Turns the selected instrument's MIDI input on or off.
  Future<void> setMidiEnabled({required bool enabled}) async {
    final instrument = state.selected;
    if (instrument == null) return;
    _told(
      await _settings.setMidiInput(
        instrument.id,
        instrument.midi.copyWith(enabled: enabled),
      ),
    );
  }

  /// Turns the selected instrument's computer keys on or off.
  Future<void> setComputerKeysEnabled({required bool enabled}) async {
    final instrument = state.selected;
    if (instrument == null) return;
    _told(
      await _settings.setComputerKeys(
        instrument.id,
        ComputerKeys(enabled: enabled, mappings: instrument.keys.mappings),
      ),
    );
  }

  /// Sends the selected instrument's slot to the engine again after its
  /// audio could not start.
  void retryAudio() {
    final instrument = state.selected;
    if (instrument != null) _instruments.retryAudio(instrument.id);
  }

  /// Returns the voice limit to its default.
  void restoreVoiceLimit() => _instruments.restoreVoiceLimit();

  // ---- the touch keyboard ----

  /// Starts [note] on the selected instrument for [pointer].
  void press(int pointer, int note) {
    final instrument = state.selected;
    if (instrument == null || state.dialog != null) return;
    release(pointer);
    final token = _instruments.notes.press(instrument.id, [note]);
    if (token == null) return;
    _tokens[pointer] = token;
    emit(state.copyWith(held: {...state.held, pointer: note}));
  }

  /// Ends [pointer]'s note.
  void release(int pointer) {
    final token = _tokens.remove(pointer);
    if (token == null) return;
    _instruments.notes.release(token);
    emit(state.copyWith(held: {...state.held}..remove(pointer)));
  }

  void _releaseAll() => _tokens.keys.toList().forEach(release);

  @override
  Future<void> close() async {
    _releaseAll();
    final dialog = state.dialog;
    _stopListening();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    final provisional = dialog?.provisionalId;
    await super.close();
    if (provisional != null) await _settings.remove(provisional);
  }
}
