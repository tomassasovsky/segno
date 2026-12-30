import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:controller_repository/controller_repository.dart'
    show ControllerSourceKind, MidiInputMessage;
import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/controller_editor_state.dart';
import 'package:segno/looper/model/owned_setting.dart';

export 'package:segno/instruments/cubit/controller_editor_state.dart';

/// The lowest and highest note a view of the mapping editor's keyboard may
/// start on: two octaves and a C fit below 127.
const int _lowestView = 0;
const int _highestView = 96;

/// An instrument's `Played by` editors (boards `InstrMidiInput`, `InstrKeys`,
/// `InstrKeyEdit` and `InstrPedalNotes`): the MIDI input with its note and
/// pad remaps, or the computer key mappings, held as one draft while the
/// sheet is open, with Learn of a mapping's control and notes. The notes
/// the pedals play open the mapping editor alone, which saves and closes.
///
/// Nested pages change only the draft: the remap list's Cancel restores the
/// remaps it opened with, the mapping editor's Cancel drops its mapping.
/// Done saves the whole draft in one write, so the engine is given one
/// routing table; Cancel of the sheet saves nothing.
class ControllerEditorCubit extends Cubit<ControllerEditorState> {
  /// Creates a [ControllerEditorCubit] editing instrument [instrumentId]'s
  /// [kind] of controller.
  new({
    required InstrumentSettings settings,
    required MidiDeviceRepository midi,
    required String instrumentId,
    required ControllerKind kind,
  }) : _settings = settings,
       super(_initial(settings, midi.connection, instrumentId, kind)) {
    emit(state.copyWith(layered: _layered(state.midi)));
    _opened = _current();
    _subscriptions.addAll([
      midi.connections.listen(_onConnection),
      midi.messages.listen(_onMessage),
      settings.repository.states.listen(_onRuntime),
    ]);
  }

  /// What the sheet edits of [instrument], without whether each controller is
  /// on: the Played by toggle writes that, never the sheet.
  Object _edited(Instrument instrument) => switch (state.kind) {
    ControllerKind.midi => instrument.midi.copyWith(enabled: false),
    ControllerKind.keys => ComputerKeys(mappings: instrument.keys.mappings),
    ControllerKind.buttons => instrument.buttonNotes.join(','),
  };

  /// What the sheet edits now in the engine's working copy, which every
  /// write reaches first; null once the instrument is gone.
  Object? _current() {
    final instrument = _settings.repository.workingCopy.byId(
      state.instrumentId,
    );
    return instrument == null ? null : _edited(instrument);
  }

  /// What the sheet edits, as it was when the sheet opened.
  late final Object? _opened;

  /// Closes the sheet as a Cancel when what it edits changes or the
  /// instrument goes while it is open, other than by its own save.
  void _onRuntime(InstrumentsState runtime) {
    if (isClosed || _locked) return;
    final now = runtime.workingCopy.byId(state.instrumentId);
    if (now == null || _edited(now) != _opened) {
      emit(state.copyWith(dropped: true));
    }
  }

  static ControllerEditorState _initial(
    InstrumentSettings settings,
    MidiConnection connection,
    String id,
    ControllerKind kind,
  ) {
    final instrument = settings.repository.workingCopy.byId(id);
    final midi = instrument?.midi ?? const MidiNoteInput();
    final keys = instrument?.keys.mappings ?? const <KeyMapping>[];
    final editor = kind == ControllerKind.buttons
        ? _draftOf(instrument?.buttonNotes ?? const [])
        : null;
    return ControllerEditorState(
      kind: kind,
      instrumentId: id,
      midi: midi,
      midiOpened: midi,
      keys: keys,
      keysOpened: keys,
      editor: editor,
      editorBefore: editor,
      ports: _ports(connection, midi.deviceId),
    );
  }

  /// The devices offered: those plugged in, then those seen this run, then
  /// the one the draft names when it was never seen.
  static List<MidiPort> _ports(MidiConnection connection, String? named) {
    final names = {
      for (final d in connection.devices) d.id: d.name,
      for (final MapEntry(:key, :value) in connection.names.entries) key: value,
    };
    if (named != null) names.putIfAbsent(named, () => named);
    return [
      for (final MapEntry(key: id, value: name) in names.entries)
        MidiPort(
          id: id,
          name: name,
          online: connection.devices.any((d) => d.id == id),
        ),
    ];
  }

  final InstrumentSettings _settings;
  final _subscriptions = <StreamSubscription<Object?>>[];

  void _onConnection(MidiConnection connection) {
    if (isClosed) return;
    emit(state.copyWith(ports: _ports(connection, state.midi.deviceId)));
  }

  /// The other instruments that sound together with this one: one of the two
  /// is a layer, and both play from [midi]'s device on an overlapping
  /// channel and range.
  List<String> _layered(MidiNoteInput midi) => [
    for (final other in _settings.confirmed.instruments)
      if (other.id != state.instrumentId &&
          other.midi.enabled &&
          (other.midi.layer || midi.layer) &&
          other.midi.deviceId != null &&
          other.midi.deviceId == midi.deviceId &&
          (other.midi.channel == null ||
              midi.channel == null ||
              other.midi.channel == midi.channel) &&
          other.midi.low <= midi.high &&
          other.midi.high >= midi.low)
        other.name,
  ];

  void _setMidi(MidiNoteInput midi) =>
      _change(state.copyWith(midi: midi, layered: _layered(midi)));

  /// Whether the draft is fixed: Done's write runs, or the sheet is closing.
  bool get _locked => state.saving || state.finished || state.dropped;

  /// Takes an edit of the draft, unless it is [_locked]: an edit made then
  /// would be lost without a word when the sheet closes.
  void _change(ControllerEditorState next) {
    if (_locked) return;
    emit(next);
  }

  // ---- MIDI input ----

  /// Plays the instrument from device [id].
  void selectDevice(String id) => _setMidi(state.midi.copyWith(deviceId: id));

  /// Receives on channel [channel] (1..16), or on all of them at 0 and
  /// below.
  void setChannel(int channel) {
    final clamped = channel.clamp(0, 16);
    _setMidi(
      clamped == 0
          ? state.midi.copyWith(clearChannel: true)
          : state.midi.copyWith(channel: clamped),
    );
  }

  /// Sets the lowest note played, kept within 0 and the highest.
  void setLow(int note) =>
      _setMidi(state.midi.copyWith(low: note.clamp(0, state.midi.high)));

  /// Sets the highest note played, kept within the lowest and 127.
  void setHigh(int note) =>
      _setMidi(state.midi.copyWith(high: note.clamp(state.midi.low, 127)));

  /// Opens the note and pad remaps.
  void openRemaps() {
    if (state.kind != ControllerKind.midi || state.remapsOpen) return;
    _change(state.copyWith(remapsOpen: true, midiBefore: state.midi));
  }

  /// Closes the remaps, keeping their edits in the draft.
  void keepRemaps() {
    if (!state.remapsOpen || state.editor != null) return;
    _change(state.copyWith(remapsOpen: false));
  }

  /// Closes the remaps with the MIDI input they opened with.
  void cancelRemaps() {
    if (!state.remapsOpen || state.editor != null) return;
    _change(state.copyWith(remapsOpen: false));
    _setMidi(state.midiBefore);
  }

  /// One page back: the mapping editor to its list, the remaps to MIDI
  /// input. On the sheet's own page it does nothing.
  void back() {
    if (state.editor != null) {
      cancelMapping();
    } else {
      cancelRemaps();
    }
  }

  // ---- the rows ----

  /// Opens the mapping editor on a new row.
  void addMapping() {
    if (!state.canAdd) return;
    _openEditor(const MappingDraft());
  }

  /// Opens the mapping editor on row [index].
  void editMapping(int index) {
    final sources = state.sources;
    if (index < 0 || index >= sources.length) return;
    _openEditor(
      _draftOf(state.rowNotes[index], index: index, source: sources[index]),
    );
  }

  void _openEditor(MappingDraft draft) =>
      _change(state.copyWith(editor: () => draft, editorBefore: draft));

  static MappingDraft _draftOf(
    List<int> notes, {
    int? index,
    MappingSource? source,
  }) => MappingDraft(
    index: index,
    source: source,
    notes: notes,
    viewBase: notes.isEmpty ? 60 : _viewOf(notes.first),
  );

  static int _viewOf(int note) =>
      (note - note % 12).clamp(_lowestView, _highestView);

  // ---- the mapping editor ----

  void _edit(MappingDraft Function(MappingDraft draft) change) {
    final draft = state.editor;
    if (draft == null) return;
    _change(state.copyWith(editor: () => change(draft)));
  }

  /// Starts Learn of the control, or stops it.
  void learnSource() => _edit(
    (d) => d.copyWith(
      learning: () =>
          d.learning == MappingLearn.source ? null : MappingLearn.source,
      keyRefused: false,
    ),
  );

  /// Starts Learn of the notes by playing MIDI, or stops it.
  void learnNotes() => _edit(
    (d) => d.copyWith(
      learning: () =>
          d.learning == MappingLearn.notes ? null : MappingLearn.notes,
    ),
  );

  /// Stops Learn, whichever it was, keeping what it heard.
  void stopLearn() =>
      _edit((d) => d.copyWith(learning: () => null, keyRefused: false));

  /// The key labelled [label] went down while Learn waits for a computer
  /// key: a letter, number or punctuation key becomes the control; any
  /// other key is refused and Learn waits on.
  void learnKey(String label) {
    final draft = state.editor;
    if (state.kind != ControllerKind.keys ||
        draft == null ||
        draft.learning != MappingLearn.source) {
      return;
    }
    if (label.length != 1 || label.trim().isEmpty) {
      _edit((d) => d.copyWith(keyRefused: true));
      return;
    }
    _edit(
      (d) => d.copyWith(
        source: KeySource(label.toUpperCase()),
        learning: () => null,
        keyRefused: false,
      ),
    );
  }

  void _onMessage(MidiInputMessage message) {
    final draft = state.editor;
    final input = message.input;
    if (isClosed || draft == null || !input.isPress) return;
    final note = input.kind == ControllerSourceKind.midiNote;
    switch (draft.learning) {
      case MappingLearn.notes when note:
        _addNote(input.id);
      case MappingLearn.source
          when state.kind == ControllerKind.midi &&
              (note || input.kind == ControllerSourceKind.midiCc):
        final device = state.midi.deviceId;
        // A remap plays from the instrument's own device: Learn hears that
        // one, or, before a device is chosen, the one played, which the
        // mapping holds until Use mapping.
        if (device != null && device != message.session.device) return;
        _edit(
          (d) => d.copyWith(
            source: MidiSource(
              trigger: note ? RemapTrigger.note : RemapTrigger.controller,
              number: input.id,
              channel: input.midiChannel + 1,
            ),
            learning: () => null,
            device: device == null ? message.session.device : null,
          ),
        );
      case _:
        return;
    }
  }

  void _addNote(int note) => _edit((d) {
    if (d.notes.contains(note) || d.notes.length >= maxMappingNotes) return d;
    return d.copyWith(notes: [...d.notes, note]..sort());
  });

  /// Adds [note] to the mapping, or takes it out when it is in.
  void toggleNote(int note) {
    final draft = state.editor;
    if (draft == null || note < 0 || note > 127) return;
    if (draft.notes.contains(note)) {
      _edit((d) => d.copyWith(notes: [...d.notes]..remove(note)));
    } else {
      _addNote(note);
    }
  }

  /// Moves the keyboard's view [octaves] octaves; the notes stay.
  void pageView(int octaves) => _edit(
    (d) => d.copyWith(
      viewBase: (d.viewBase + 12 * octaves).clamp(_lowestView, _highestView),
    ),
  );

  /// Closes the mapping editor with nothing changed.
  void cancelMapping() {
    if (state.editor == null) return;
    if (state.kind == ControllerKind.buttons) {
      _change(state.copyWith(finished: true));
      return;
    }
    _change(state.copyWith(editor: () => null));
  }

  /// Takes the row being edited out of the draft and returns to the list.
  void removeMapping() {
    final index = state.editor?.index;
    if (index == null) return;
    _change(
      state.kind == ControllerKind.keys
          ? state.copyWith(
              keys: [...state.keys]..removeAt(index),
              editor: () => null,
            )
          : state.copyWith(
              midi: state.midi.copyWith(
                remaps: [...state.midi.remaps]..removeAt(index),
              ),
              editor: () => null,
            ),
    );
  }

  /// Keeps the editor's mapping in the draft and returns to the list; the
  /// notes played by buttons have no list, so they are saved.
  void keepMapping() {
    final draft = state.editor;
    if (draft == null || !state.canKeep) return;
    if (state.kind == ControllerKind.buttons) {
      unawaited(done());
      return;
    }
    final source = draft.source!;
    final index = draft.index;
    List<T> put<T>(List<T> rows, T row) =>
        index == null ? [...rows, row] : ([...rows]..[index] = row);
    switch (source) {
      case KeySource(:final key):
        _change(
          state.copyWith(
            keys: put(state.keys, KeyMapping(key: key, notes: draft.notes)),
            editor: () => null,
          ),
        );
      case MidiSource(:final trigger, :final number, :final channel):
        _setMidi(
          state.midi.copyWith(
            deviceId: draft.device,
            remaps: put(
              state.midi.remaps,
              NoteRemap(
                trigger: trigger,
                number: number,
                channel: channel,
                notes: draft.notes,
              ),
            ),
          ),
        );
        _change(state.copyWith(editor: () => null));
    }
  }

  // ---- the sheet ----

  /// Saves the draft as one write; the sheet closes once it is saved
  /// ([ControllerEditorState.finished]) and stays open when it is not.
  /// Whether the instrument plays from the controller stays as its toggle
  /// left it.
  Future<void> done() async {
    if (_locked || state.page != state.sheet) return;
    final instrument = _settings.repository.workingCopy.byId(
      state.instrumentId,
    );
    if (instrument == null || _edited(instrument) != _opened) {
      emit(state.copyWith(dropped: true));
      return;
    }
    emit(state.copyWith(saving: true));
    final next = instrument.copyWith(
      midi: state.midi.copyWith(enabled: instrument.midi.enabled),
      keys: ComputerKeys(
        enabled: instrument.keys.enabled,
        mappings: state.keys,
      ),
      buttonNotes: state.editor?.notes,
    );
    final outcome = await switch (state.kind) {
      ControllerKind.midi => _settings.setMidiInput(next.id, next.midi),
      ControllerKind.keys => _settings.setComputerKeys(next.id, next.keys),
      ControllerKind.buttons => _settings.setButtonNotes(
        next.id,
        next.buttonNotes,
      ),
    };
    if (isClosed) return;
    // A save that took leaves what it wrote; one that failed leaves what
    // was there. Anything else is a change made meanwhile (a session load
    // that superseded the write): the draft is not saved, and the sheet
    // says so as it closes.
    final saved = outcome.isOk || outcome.status == SettingStatus.superseded;
    if (_current() != (saved ? _edited(next) : _opened)) {
      emit(state.copyWith(saving: false, dropped: true));
      return;
    }
    emit(
      state.copyWith(
        saving: false,
        finished: saved,
        failures: saved ? state.failures : state.failures + 1,
      ),
    );
  }

  @override
  Future<void> close() async {
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await super.close();
  }
}
