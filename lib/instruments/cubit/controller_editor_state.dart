import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';

/// Which of an instrument's `Played by` editors a sheet holds.
enum ControllerKind {
  /// The MIDI input sheet (board `InstrMidiInput`), with its note and pad
  /// remaps.
  midi,

  /// The computer key mappings (board `InstrKeys`), on desktop builds only
  /// (D9).
  keys,

  /// The notes pedals and MIDI buttons play (board `InstrPedalNotes`): the
  /// mapping editor alone, with no control to learn.
  buttons,
}

/// What the mapping editor's Learn waits for.
enum MappingLearn {
  /// The control: a computer key, or a MIDI note or controller.
  source,

  /// The notes to play, one per MIDI note played.
  notes,
}

/// What plays a mapping.
sealed class MappingSource extends Equatable {
  const new();
}

/// A computer key, by the label the keyboard reports (`A`, `;`, `1`).
final class KeySource extends MappingSource {
  /// Creates a [KeySource].
  const new(this.key);

  /// The key's label, upper case.
  final String key;

  @override
  List<Object?> get props => [key];
}

/// A note or controller on the instrument's MIDI device.
final class MidiSource extends MappingSource {
  /// Creates a [MidiSource].
  const new({required this.trigger, required this.number, this.channel});

  /// Note or controller.
  final RemapTrigger trigger;

  /// The note or controller number, 0..127.
  final int number;

  /// The channel it arrived on, 1..16, or null for any.
  final int? channel;

  @override
  List<Object?> get props => [trigger, number, channel];
}

/// The source of [remap].
MidiSource sourceOfRemap(NoteRemap remap) => MidiSource(
  trigger: remap.trigger,
  number: remap.number,
  channel: remap.channel,
);

/// One mapping being added or edited (board `InstrKeyEdit`): its source, the
/// notes it plays and the touch keyboard's view.
class MappingDraft extends Equatable {
  /// Creates a [MappingDraft].
  const new({
    this.index,
    this.source,
    this.notes = const [],
    this.viewBase = 60,
    this.learning,
    this.keyRefused = false,
    this.device,
  });

  /// The row it replaces, or null for a new one.
  final int? index;

  /// What plays it, or null before Learn.
  final MappingSource? source;

  /// The notes it plays, ascending.
  final List<int> notes;

  /// The touch keyboard's lowest note: a C, C3 (60) at first (D11).
  final int viewBase;

  /// What Learn waits for, or null.
  final MappingLearn? learning;

  /// Whether Learn was last given a key it cannot map (Enter, a modifier).
  final bool keyRefused;

  /// The device Learn heard the source from, when the MIDI input had none:
  /// Use these notes makes it the input's device, Cancel forgets it.
  final String? device;

  /// A copy with the given fields replaced.
  MappingDraft copyWith({
    MappingSource? source,
    List<int>? notes,
    int? viewBase,
    MappingLearn? Function()? learning,
    bool? keyRefused,
    String? device,
  }) => MappingDraft(
    index: index,
    source: source ?? this.source,
    notes: notes ?? this.notes,
    viewBase: viewBase ?? this.viewBase,
    learning: learning != null ? learning() : this.learning,
    keyRefused: keyRefused ?? this.keyRefused,
    device: device ?? this.device,
  );

  @override
  List<Object?> get props => [
    index,
    source,
    notes,
    viewBase,
    learning,
    keyRefused,
    device,
  ];
}

/// A MIDI device the sheet offers, from the shared inventory.
class MidiPort extends Equatable {
  /// Creates a [MidiPort].
  const new({required this.id, required this.name, required this.online});

  /// The device's inventory id.
  final String id;

  /// Its name.
  final String name;

  /// Whether it is plugged in now.
  final bool online;

  @override
  List<Object?> get props => [id, name, online];
}

/// The page of the sheet in view.
enum ControllerPage {
  /// MIDI input, or the computer key mappings.
  main,

  /// The note and pad remaps of the MIDI input.
  remaps,

  /// One mapping's editor.
  mapping,
}

/// An instrument's controller editor: one draft of its MIDI input or its
/// computer keys, nested pages included, saved as one on Done.
class ControllerEditorState extends Equatable {
  /// Creates a [ControllerEditorState].
  const new({
    required this.kind,
    required this.instrumentId,
    this.midi = const MidiNoteInput(),
    this.keys = const [],
    this.remapsOpen = false,
    this.midiBefore = const MidiNoteInput(),
    this.editor,
    this.editorBefore,
    this.midiOpened = const MidiNoteInput(),
    this.keysOpened = const [],
    this.ports = const [],
    this.layered = const [],
    this.saving = false,
    this.finished = false,
    this.failures = 0,
    this.dropped = false,
  });

  /// Which editor this is.
  final ControllerKind kind;

  /// The instrument edited.
  final String instrumentId;

  /// The MIDI input draft.
  final MidiNoteInput midi;

  /// The computer key rows draft.
  final List<KeyMapping> keys;

  /// Whether the remap list is open over the MIDI input.
  final bool remapsOpen;

  /// The MIDI input as it was when the remap list opened: its Cancel
  /// restores it, the remaps and any device a kept mapping chose.
  final MidiNoteInput midiBefore;

  /// The mapping being edited, or null.
  final MappingDraft? editor;

  /// The mapping as its editor opened it, or null without one.
  final MappingDraft? editorBefore;

  /// The MIDI input as the sheet opened it.
  final MidiNoteInput midiOpened;

  /// The computer key rows as the sheet opened them.
  final List<KeyMapping> keysOpened;

  /// The devices to choose from.
  final List<MidiPort> ports;

  /// The other instruments the MIDI input draft layers with: same device,
  /// overlapping channel and range.
  final List<String> layered;

  /// Whether Done's save runs.
  final bool saving;

  /// Whether Done saved: the sheet closes.
  final bool finished;

  /// Counts failed saves, so each is told.
  final int failures;

  /// Whether the instrument changed or went elsewhere (a session load, a
  /// removal) while the sheet was open: it closes as a Cancel, so Done
  /// never writes a stale draft over it.
  final bool dropped;

  /// The page in view.
  ControllerPage get page => editor != null
      ? ControllerPage.mapping
      : remapsOpen
      ? ControllerPage.remaps
      : ControllerPage.main;

  /// The sheet's own page, where Back closes it.
  ControllerPage get sheet => kind == ControllerKind.buttons
      ? ControllerPage.mapping
      : ControllerPage.main;

  /// Whether the page in view has edits that leaving it would drop.
  bool get changed => switch (page) {
    ControllerPage.mapping =>
      editor!.source != editorBefore?.source ||
          MappingDraft(notes: editor!.notes) !=
              MappingDraft(notes: editorBefore?.notes ?? const []),
    ControllerPage.remaps => midi != midiBefore,
    ControllerPage.main =>
      midi != midiOpened ||
          ComputerKeys(mappings: keys) != ComputerKeys(mappings: keysOpened),
  };

  /// Whether the page in view can keep its edits as they are.
  bool get canKeepPage => page != ControllerPage.mapping || canKeep;

  /// The sources of the rows the mapping editor adds to, in order.
  List<MappingSource> get sources => kind == ControllerKind.keys
      ? [for (final k in keys) KeySource(k.key.toUpperCase())]
      : [for (final r in midi.remaps) sourceOfRemap(r)];

  /// The notes each row plays, in order.
  List<List<int>> get rowNotes => kind == ControllerKind.keys
      ? [for (final k in keys) k.notes]
      : [for (final r in midi.remaps) r.notes];

  /// Whether another row already has the editor's source.
  bool get conflict {
    final draft = editor;
    final source = draft?.source;
    if (draft == null || source == null) return false;
    final all = sources;
    for (var i = 0; i < all.length; i++) {
      if (i != draft.index && all[i] == source) return true;
    }
    return false;
  }

  /// Whether Use these notes can keep the editor's mapping.
  bool get canKeep {
    final draft = editor;
    return draft != null &&
        (kind == ControllerKind.buttons || draft.source != null) &&
        draft.notes.isNotEmpty &&
        !conflict;
  }

  /// Whether the editor's mapping holds as many notes as one may.
  bool get notesFull => (editor?.notes.length ?? 0) >= maxMappingNotes;

  /// Whether another row can be added.
  bool get canAdd =>
      kind == ControllerKind.keys || midi.remaps.length < maxRemaps;

  /// A copy with the given fields replaced.
  ControllerEditorState copyWith({
    MidiNoteInput? midi,
    List<KeyMapping>? keys,
    bool? remapsOpen,
    MidiNoteInput? midiBefore,
    MappingDraft? Function()? editor,
    MappingDraft? editorBefore,
    List<MidiPort>? ports,
    List<String>? layered,
    bool? saving,
    bool? finished,
    int? failures,
    bool? dropped,
  }) => ControllerEditorState(
    kind: kind,
    instrumentId: instrumentId,
    midi: midi ?? this.midi,
    keys: keys ?? this.keys,
    remapsOpen: remapsOpen ?? this.remapsOpen,
    midiBefore: midiBefore ?? this.midiBefore,
    editor: editor != null ? editor() : this.editor,
    editorBefore: editorBefore ?? this.editorBefore,
    midiOpened: midiOpened,
    keysOpened: keysOpened,
    ports: ports ?? this.ports,
    layered: layered ?? this.layered,
    saving: saving ?? this.saving,
    finished: finished ?? this.finished,
    failures: failures ?? this.failures,
    dropped: dropped ?? this.dropped,
  );

  @override
  List<Object?> get props => [
    kind,
    instrumentId,
    midi,
    keys,
    remapsOpen,
    midiBefore,
    editor,
    editorBefore,
    midiOpened,
    keysOpened,
    ports,
    layered,
    saving,
    finished,
    failures,
    dropped,
  ];
}
