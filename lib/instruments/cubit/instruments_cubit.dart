import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/instruments_page_state.dart';
import 'package:segno/looper/model/owned_setting.dart';

export 'package:segno/instruments/cubit/instruments_page_state.dart';

/// The Instruments page (#1197 Part 7a): the strip, the selected
/// instrument's sound card, the sound dialog with Listen and its Ableton
/// section (SEG-109 P6), and the touch keyboard.
///
/// Definitions change through [InstrumentSettings], which saves them; drafts,
/// auditions and notes go to its repository, which never saves them.
class InstrumentsCubit extends Cubit<InstrumentsPageState> {
  /// Creates an [InstrumentsCubit]; [ableton] lists the Live presets of
  /// the dialog's Ableton section, which a build without it does not show.
  new({
    required InstrumentSettings settings,
    required MidiDeviceRepository midi,
    AbletonLibraryRepository? ableton,
  }) : _settings = settings,
       _instruments = settings.repository,
       _ableton = ableton,
       _found = ableton?.library,
       super(
         _initial(
           settings.repository,
           midi.connection,
           ableton?.library.withSaved(settings.savedSounds),
         ),
       ) {
    _subscriptions.addAll([
      _instruments.states.listen(_onRuntime),
      midi.connections.listen(_onMidi),
      if (ableton != null) ...[
        ableton.libraries.listen((library) {
          _found = library;
          _onAbleton(library.withSaved(_settings.savedSounds));
        }),
        settings.savedSoundsChanges.listen((saved) {
          if (_found case final found?) _onAbleton(found.withSaved(saved));
        }),
      ],
    ]);
  }

  /// The presets the library found, before the saved sounds join them.
  AbletonLibrary? _found;

  static InstrumentsPageState _initial(
    InstrumentRepository repository,
    MidiConnection midi,
    AbletonLibrary? ableton,
  ) {
    final sounds = repository.sounds;
    return InstrumentsPageState(
      runtime: repository.state,
      selectedId: repository.state.chosen?.id,
      ableton: ableton,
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
  final AbletonLibraryRepository? _ableton;
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// Touch notes sounding, by pointer: the note's token.
  final _tokens = <int, int>{};

  /// The add or sound change Use sound started, while it runs: one at a
  /// time, and Listen and the dialog wait for it.
  Future<void>? _pending;

  void _onRuntime(InstrumentsState runtime) {
    if (isClosed) return;
    // A session recall can end a new instrument's audition under the dialog.
    final dialog = state.dialog;
    final ended =
        dialog != null &&
        dialog.adding &&
        dialog.listening &&
        !_settings.auditioningNew;
    // The preset the dialog opened on stands for the sound the instrument
    // had then: once that sound changes, it is a pick like any other.
    final target = dialog?.targetId;
    final stale =
        dialog?.openedOn != null &&
        target != null &&
        runtime.workingCopy.byId(target)?.sound !=
            state.runtime.workingCopy.byId(target)?.sound;
    emit(
      state.copyWith(
        runtime: runtime,
        dialog: ended || stale
            ? () => dialog!.copyWith(
                listening: ended ? false : null,
                openedOn: stale ? () => null : null,
              )
            : null,
      ),
    );
  }

  void _onAbleton(AbletonLibrary library) {
    if (isClosed) return;
    emit(state.copyWith(ableton: () => library));
    final at = state.dialog?.ableton;
    if (at == null) return;
    final still = _listed(at, library);
    if (still == at) return;
    // What the dialog shows went (its drive was pulled): Listen stops, and
    // the section steps back to the deepest level still listed.
    _stopListening();
    emit(
      state.copyWith(
        dialog: () => state.dialog!.copyWith(ableton: () => still),
      ),
    );
  }

  /// The deepest level of [at] that [library] still lists.
  AbletonBrowse _listed(AbletonBrowse at, AbletonLibrary library) {
    final device = at.device == null ? null : library.byDevice(at.device!);
    if (device == null) return const AbletonBrowse();
    final folder = device.folders.where((f) => f.name == at.folder).firstOrNull;
    if (folder == null) return AbletonBrowse(device: at.device);
    if (at.pick != null && !folder.presets.any((p) => p.path == at.pick)) {
      return AbletonBrowse(device: at.device, folder: at.folder);
    }
    return at;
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

  /// Shows instrument [id] on the card and has the keyboard play it, so the
  /// one being edited is the one heard; the card it leaves drops its
  /// parameter drafts.
  void select(String id) {
    if (state.dialog != null) return;
    _releaseAll();
    _discardDrafts();
    _instruments.choose(id);
    emit(state.copyWith(selectedId: () => id));
  }

  // The repository's own state: the page's copy arrives a turn later.
  void _discardDrafts() => _instruments.state.drafts.keys.toList().forEach(
    _instruments.discardDraft,
  );

  // ---- the sound dialog ----

  /// Opens the sound dialog to add an instrument, on Electric keys (the
  /// reference's default).
  void openAdd() {
    if (state.dialog != null || _pending != null) return;
    _releaseAll();
    final keys = state.sound('keys') ?? _firstSound;
    if (keys == null) return;
    emit(
      state.copyWith(
        dialog: () => SoundDialog(family: keys.family, choice: keys.id),
      ),
    );
    _listen();
  }

  /// Opens the sound dialog for the selected instrument, on its sound; an
  /// instrument whose sound this build lacks opens with nothing picked. One
  /// playing a Live preset opens in the Ableton section ([_browseTo]).
  void openChooseSound() {
    final instrument = state.selected;
    if (state.dialog != null ||
        _pending != null ||
        instrument == null ||
        state.library.isEmpty) {
      return;
    }
    _releaseAll();
    final ableton = _ownBrowse(instrument);
    emit(
      state.copyWith(
        dialog: () => _onOwnSound(
          SoundDialog(
            targetId: instrument.id,
            family: state.library.first.family,
            openedOn: ableton?.pick,
          ),
          instrument,
        ),
      ),
    );
    // It opens on the instrument's own sound: the keys play the
    // instrument as it is until another sound is picked.
  }

  /// Where the Ableton section shows [instrument]'s own sound, or null
  /// when it plays a built-in sound.
  AbletonBrowse? _ownBrowse(Instrument instrument) =>
      switch (instrument.sound) {
        final AbletonSound preset when state.ableton != null => _browseTo(
          preset,
        ),
        _ => null,
      };

  /// [dialog] picking [instrument]'s own sound, the one it plays when
  /// nothing is listened to: its family and sound, or its preset.
  SoundDialog _onOwnSound(SoundDialog dialog, Instrument instrument) {
    final sound = state.sound(instrument.soundId);
    return dialog.copyWith(
      family: sound?.family ?? dialog.family,
      choice: () => sound?.id,
      ableton: () => _ownBrowse(instrument),
    );
  }

  /// Where the Ableton section opens for [sound]: the folder of the listed
  /// preset holding exactly it, picked; else (its values were edited) the
  /// one preset it can have come from, picked, or, when there are several,
  /// the first one's folder with nothing picked; its device when none is
  /// listed; the device list when its device has no presets listed. A rack is
  /// listed apart from the device it plays, so every device is looked at.
  AbletonBrowse _browseTo(AbletonSound sound) {
    final library = state.ableton;
    final from = [
      for (final device in library?.devices ?? const <AbletonDeviceGroup>[])
        for (final folder in device.folders)
          for (final entry in folder.presets)
            if (entry.name == sound.presetName &&
                entry.sound?.withValues(sound.values) == sound)
              (
                exact: entry.sound == sound,
                at: AbletonBrowse(
                  device: device.device,
                  folder: folder.name,
                  pick: entry.path,
                ),
              ),
    ];
    final exact = from.where((each) => each.exact).firstOrNull;
    if (exact != null) return exact.at;
    return switch (from) {
      [] => AbletonBrowse(device: library?.byDevice(sound.device)?.device),
      [final one] => one.at,
      [final first, ...] => AbletonBrowse(
        device: first.at.device,
        folder: first.at.folder,
      ),
    };
  }

  InstrumentSound? get _firstSound =>
      state.library.isEmpty ? null : state.library.first.sounds.first;

  /// Shows [family]'s sounds and picks its first (the reference's choice).
  void pickFamily(SoundFamily family) {
    final dialog = state.dialog;
    if (dialog == null || (dialog.family == family && dialog.ableton == null)) {
      return;
    }
    final group = state.library.where((g) => g.family == family).firstOrNull;
    if (group == null) return;
    _stopListening();
    emit(
      state.copyWith(
        dialog: () => state.dialog!.copyWith(
          family: family,
          choice: () => group.sounds.first.id,
          ableton: () => null,
        ),
      ),
    );
    _listen();
  }

  /// Shows the Ableton section's device list, with nothing picked; ignored
  /// where it is shown already, or in a build that reads no presets.
  void openAbleton() {
    final dialog = state.dialog;
    if (dialog == null || dialog.ableton != null || state.ableton == null) {
      return;
    }
    _stopListening();
    emit(
      state.copyWith(
        dialog: () =>
            state.dialog!.copyWith(ableton: () => const AbletonBrowse()),
      ),
    );
  }

  /// Goes to a level of the Ableton section: the device list, [device]'s
  /// folders, or its [folder]'s presets, with nothing picked.
  void browseAbleton({String? device, String? folder}) {
    final dialog = state.dialog;
    final at = AbletonBrowse(device: device, folder: folder);
    if (dialog == null || dialog.ableton == null || dialog.ableton == at) {
      return;
    }
    _stopListening();
    emit(
      state.copyWith(dialog: () => state.dialog!.copyWith(ableton: () => at)),
    );
  }

  /// Picks the preset at [path] in the open folder and listens to it. A
  /// preset that cannot play is picked too, so its row says why, but it is
  /// not heard and the confirm stays off. Picking it again listens again
  /// when listening stopped (the app was hidden).
  void pickPreset(String path) {
    final dialog = state.dialog;
    final at = dialog?.ableton;
    if (dialog == null || at == null || at.folder == null) return;
    if (at.pick == path) {
      _listen();
      return;
    }
    _stopListening();
    emit(
      state.copyWith(
        dialog: () => state.dialog!.copyWith(
          ableton: () =>
              AbletonBrowse(device: at.device, folder: at.folder, pick: path),
        ),
      ),
    );
    _listen();
  }

  /// Reads Internal and every plugged-in drive for presets again (Look
  /// again).
  void lookAgain() {
    if (_ableton case final library?) unawaited(library.rescan());
  }

  /// Picks [soundId] and listens to it. Picking it again listens again
  /// when listening stopped (the app was hidden).
  void pickSound(String soundId) {
    final dialog = state.dialog;
    if (dialog == null) return;
    if (dialog.choice == soundId) {
      _listen();
      return;
    }
    _stopListening();
    emit(
      state.copyWith(
        dialog: () => state.dialog!.copyWith(choice: () => soundId),
      ),
    );
    _listen();
  }

  /// Listens to the picked sound (Choose a sound's `Listening`): the touch
  /// keys play it ([press]) until another is picked or the page closes.
  /// Choosing a sound plays it on the instrument; adding plays it as a new
  /// instrument that is never saved ([InstrumentSettings.auditionNew]).
  /// Nothing is heard while Use sound runs, or with nothing playable
  /// picked.
  void _listen() {
    final dialog = state.dialog;
    if (dialog == null || dialog.listening) return;
    final sound = state.dialogSound;
    if (sound == null || _pending != null) return;
    if (dialog.targetId case final target?) {
      if (!_instruments.listen(target, sound).isOk) {
        // The instrument still plays its own sound, so the page shows that
        // one picked, and the keys or pads that suit it.
        if (state.runtime.workingCopy.byId(target) case final instrument?) {
          emit(state.copyWith(dialog: () => _onOwnSound(dialog, instrument)));
        }
        _tell(InstrumentsNotice.auditionFailed);
        return;
      }
    } else {
      final refused = switch (_settings.auditionNew(sound)) {
        NewAudition.playing => null,
        NewAudition.full => InstrumentsNotice.full,
        NewAudition.tombstoned => InstrumentsNotice.tombstoned,
        NewAudition.refused => InstrumentsNotice.auditionFailed,
      };
      if (refused != null) {
        _tell(refused);
        return;
      }
    }
    emit(state.copyWith(dialog: () => dialog.copyWith(listening: true)));
  }

  /// Adds an instrument playing [sound] named [name] (numbered when the
  /// name is taken) and returns its id, or tells why it could not.
  Future<String?> _add(Sound sound, String name) async {
    final before = {for (final i in _settings.confirmed.instruments) i.id};
    final unique = _unique(name);
    final added = await switch (sound) {
      PatchSound(:final id) => _settings.add(soundId: id, name: unique),
      final AbletonSound preset => _settings.addAbletonPreset(
        sound: preset,
        name: unique,
      ),
    };
    if (isClosed) return null;
    if (added.refusal != null) {
      _tell(
        added.refusal == AddRefusal.full
            ? InstrumentsNotice.full
            : InstrumentsNotice.tombstoned,
      );
      return null;
    }
    if (added.outcome case final outcome?) _told(outcome);
    if (added.hearLive case final hearLive?) _told(hearLive);
    for (final i in _settings.confirmed.instruments) {
      if (!before.contains(i.id)) return i.id;
    }
    return null;
  }

  /// Ends the audition, if any: the note stops, the instrument plays its
  /// saved sound again, and a new instrument's audition is discarded.
  void _stopListening() {
    _releaseAll();
    final dialog = state.dialog;
    final target = dialog?.targetId;
    if (target != null && _instruments.state.auditions.containsKey(target)) {
      _instruments.cancelAudition(target);
    }
    _settings.discardNewAudition();
    if (dialog != null && dialog.listening) {
      emit(state.copyWith(dialog: () => dialog.copyWith(listening: false)));
    }
  }

  /// Closes the dialog with nothing changed: the audition ends and nothing
  /// was saved.
  void cancelDialog() {
    if (state.dialog == null) return;
    _stopListening();
    emit(state.copyWith(dialog: () => null));
  }

  /// Adds an instrument named [name] playing the picked sound, or gives the
  /// selected instrument the picked sound: a Segno sound with its defaults,
  /// or a Live preset's values. One at a time: the dialog and Listen wait
  /// until it is done. Ignored on the Live preset the dialog opened on
  /// ([InstrumentsPageState.dialogConfirms]).
  Future<void> confirmDialog({required String name}) {
    final dialog = state.dialog;
    final sound = state.dialogSound;
    if (dialog == null ||
        sound == null ||
        !state.dialogConfirms ||
        _pending != null) {
      return Future<void>.value();
    }
    _stopListening();
    emit(state.copyWith(dialog: () => null, saving: true));
    return _pending = _confirm(dialog, sound, name).whenComplete(() {
      _pending = null;
      if (!isClosed) emit(state.copyWith(saving: false));
    });
  }

  Future<void> _confirm(SoundDialog dialog, Sound sound, String name) async {
    final target = dialog.targetId;
    if (target == null) {
      final id = await _add(sound, name);
      if (id != null && !isClosed) emit(state.copyWith(selectedId: () => id));
      return;
    }
    final instrument = _settings.confirmed.byId(target);
    if (instrument == null) return;
    final same = switch (sound) {
      PatchSound(:final id) => instrument.soundId == id,
      AbletonSound() => instrument.sound == sound,
    };
    if (same && !state.runtime.unavailable.contains(target)) return;
    _told(await switch (sound) {
      PatchSound(:final id) => _settings.chooseSound(target, id),
      final AbletonSound preset => _settings.chooseAbletonPreset(
        target,
        preset,
      ),
    });
  }

  /// [base], or [base] with the next free number when another instrument
  /// has that name.
  String _unique(String base) {
    final taken = {
      for (final i in state.runtime.workingCopy.instruments) i.name,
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

  /// Sets instrument [id]'s parameter [index] to [value] (0..100) as a
  /// draft: audible, not saved until [commitParams].
  void setParam(String id, int index, double value) {
    _instruments.setParamDraft(id, index, value.clamp(0, 100));
  }

  /// Saves instrument [id]'s parameter draft.
  Future<void> commitParams(String id) async {
    if (!_instruments.state.drafts.containsKey(id)) return;
    _told(await _settings.commitParams(id));
  }

  /// Drops instrument [id]'s parameter draft: the saved values play again.
  void discardParams(String id) => _instruments.discardDraft(id);

  /// Returns instrument [id]'s parameter [index] to the sound's default and
  /// saves it.
  Future<void> resetParam(String id, int index) async {
    final instrument = state.runtime.workingCopy.byId(id);
    final defaults = instrument == null
        ? null
        : state.sound(instrument.soundId)?.defaults;
    if (defaults == null) return;
    setParam(id, index, defaults[index]);
    await commitParams(id);
  }

  /// Turns the selected instrument's MIDI input on or off. Turned on, it is
  /// the one the keyboard plays.
  Future<void> setMidiEnabled({required bool enabled}) =>
      _setMidi((midi) => midi.copyWith(enabled: enabled));

  /// Makes the selected instrument a layer, which its device always plays,
  /// or one the keyboard changes to; it is then the one it plays.
  Future<void> setLayer({required bool layer}) =>
      _setMidi((midi) => midi.copyWith(layer: layer));

  Future<void> _setMidi(MidiNoteInput Function(MidiNoteInput midi) edit) async {
    final instrument = state.selected;
    if (instrument == null) return;
    final outcome = await _settings.setMidiInput(
      instrument.id,
      edit(instrument.midi),
    );
    if (outcome.isOk) _instruments.choose(instrument.id);
    _told(outcome);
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

  /// Starts [note] for [pointer] on the selected instrument, or, on Choose
  /// a sound, on the sound being listened to.
  void press(int pointer, int note) {
    final dialog = state.dialog;
    // On Choose a sound an instrument plays what is listened to, or its
    // own sound before another is picked.
    final id = dialog == null
        ? state.selected?.id
        : dialog.targetId ??
              (dialog.listening ? InstrumentRepository.newAuditionId : null);
    if (id == null) return;
    release(pointer);
    final token = _instruments.notes.press(id, [note]);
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

  /// The app went to the background: every note Dart holds here stops and
  /// the audition ends, a new instrument's discarded.
  void pause() {
    _releaseAll();
    _stopListening();
  }

  @override
  Future<void> close() async {
    _releaseAll();
    _stopListening();
    _discardDrafts();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await super.close();
  }
}
