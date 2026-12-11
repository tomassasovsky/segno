import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';

/// One family of the sound library and its sounds, in catalogue order. The
/// library is a list of these, so another section of sounds is more
/// entries, not another shape.
class SoundGroup extends Equatable {
  /// Creates a [SoundGroup].
  const new({required this.family, required this.sounds});

  /// The family.
  final SoundFamily family;

  /// Its sounds.
  final List<InstrumentSound> sounds;

  @override
  List<Object?> get props => [family, sounds];
}

/// Where the sound dialog's Ableton section is (SEG-109 P6): the device
/// list, one device's Live folders, or one folder's presets, and the preset
/// picked there.
class AbletonBrowse extends Equatable {
  /// Creates an [AbletonBrowse]; with nothing given, the device list.
  const new({this.device, this.folder, this.pick})
    : assert(folder == null || device != null, 'a folder is in a device'),
      assert(pick == null || folder != null, 'a preset is in a folder');

  /// The device open (its element name, `Drift`), or null for the list.
  final String? device;

  /// The Live folder open (empty for the presets at a place's root), or
  /// null for the device's folders.
  final String? folder;

  /// The path of the preset picked, or null before a pick.
  final String? pick;

  @override
  List<Object?> get props => [device, folder, pick];
}

/// The sound dialog (pen `hSy26`, `hRKQL`): adding an instrument, or
/// choosing another sound for one.
class SoundDialog extends Equatable {
  /// Creates a [SoundDialog].
  const new({
    required this.family,
    this.targetId,
    this.choice,
    this.ableton,
    this.openedOn,
    this.listening = false,
  });

  /// The instrument whose sound is being chosen, or null when adding.
  final String? targetId;

  /// The family in view.
  final SoundFamily family;

  /// The sound picked, or null before a pick (an unavailable sound's
  /// dialog opens with none).
  final String? choice;

  /// The Ableton section in view, or null while [family]'s sounds are.
  final AbletonBrowse? ableton;

  /// The path of the Live preset the dialog opened on (the instrument's
  /// own, found in the library), or null. Confirming it changes nothing:
  /// the instrument may play edited values of it, which a reload would
  /// wipe, as confirming a patch's own sound keeps its values.
  final String? openedOn;

  /// Whether Listen is playing what is picked.
  final bool listening;

  /// Whether the dialog adds an instrument.
  bool get adding => targetId == null;

  /// A copy with the given fields replaced.
  SoundDialog copyWith({
    SoundFamily? family,
    String? Function()? choice,
    AbletonBrowse? Function()? ableton,
    String? Function()? openedOn,
    bool? listening,
  }) => SoundDialog(
    targetId: targetId,
    family: family ?? this.family,
    choice: choice != null ? choice() : this.choice,
    ableton: ableton != null ? ableton() : this.ableton,
    openedOn: openedOn != null ? openedOn() : this.openedOn,
    listening: listening ?? this.listening,
  );

  @override
  List<Object?> get props => [
    targetId,
    family,
    choice,
    ableton,
    openedOn,
    listening,
  ];
}

/// What the page tells the player once, as a passing message.
enum InstrumentsNotice {
  /// Add refused: all eight instruments are in use.
  full,

  /// Add refused: the free slots are held by recorded material of removed
  /// instruments.
  tombstoned,

  /// Remove refused: a track is recording from the instrument.
  capturing,

  /// Removed, but recorded material keeps its label.
  removedKeepsLabel,

  /// Removed, but its routing could not all be cleared; the next add
  /// retries.
  notCleared,

  /// A change could not be saved.
  saveFailed,

  /// Listen could not play the new instrument's sound.
  auditionFailed,
}

/// The Instruments page's state.
class InstrumentsPageState extends Equatable {
  /// Creates an [InstrumentsPageState].
  const new({
    this.runtime = const InstrumentsState(),
    this.library = const [],
    this.ableton,
    this.parameters = const {},
    this.selectedId,
    this.dialog,
    this.saving = false,
    this.held = const {},
    this.deviceNames = const {},
    this.notice,
    this.noticeSerial = 0,
  });

  /// What the instruments repository reports: definitions and runtime
  /// facts (voices, drafts, auditions, unavailable sounds, failures).
  final InstrumentsState runtime;

  /// The sound library, family by family.
  final List<SoundGroup> library;

  /// The Ableton section's presets, or null in a build that reads none (no
  /// section is shown).
  final AbletonLibrary? ableton;

  /// Each sound's three parameters, by sound id.
  final Map<String, List<SoundParameter>> parameters;

  /// The instrument the card shows.
  final String? selectedId;

  /// The open sound dialog, or null.
  final SoundDialog? dialog;

  /// Whether Use sound's add or sound change is being saved: the dialog
  /// does not open again until it is done.
  final bool saving;

  /// Notes held on the touch keyboard, by pointer.
  final Map<int, int> held;

  /// MIDI device names by id.
  final Map<String, String> deviceNames;

  /// The latest passing message, told once per [noticeSerial].
  final InstrumentsNotice? notice;

  /// Counts [notice]s, so the same message twice is told twice.
  final int noticeSerial;

  /// The instruments in the strip.
  List<Instrument> get instruments => runtime.workingCopy.instruments;

  /// The instrument the card shows, or null when there is none.
  Instrument? get selected {
    final list = instruments;
    for (final i in list) {
      if (i.id == selectedId) return i;
    }
    return list.isEmpty ? null : list.first;
  }

  /// The sound [id], or null when this build has none or [id] is null (a
  /// Live device's sound).
  InstrumentSound? sound(String? id) {
    for (final group in library) {
      for (final s in group.sounds) {
        if (s.id == id) return s;
      }
    }
    return null;
  }

  /// The preset at [path] in the Ableton section, or null when it is not
  /// listed (its drive went, or no library).
  AbletonPresetEntry? preset(String? path) {
    if (path == null) return null;
    for (final device in ableton?.devices ?? const <AbletonDeviceGroup>[]) {
      for (final folder in device.folders) {
        for (final entry in folder.presets) {
          if (entry.path == path) return entry;
        }
      }
    }
    return null;
  }

  /// The Ableton preset the dialog has picked, or null.
  AbletonPresetEntry? get pickedPreset => preset(dialog?.ableton?.pick);

  /// What the dialog's confirm would play: the picked Segno sound with its
  /// defaults, or the picked Ableton preset's sound when it plays; null
  /// when nothing playable is picked.
  Sound? get dialogSound {
    final dialog = this.dialog;
    if (dialog == null) return null;
    if (dialog.ableton != null) return pickedPreset?.sound;
    final picked = sound(dialog.choice);
    return picked == null
        ? null
        : PatchSound(id: picked.id, params: picked.defaults);
  }

  /// Whether the dialog's confirm would change anything: something
  /// playable is picked, and it is not the Live preset the dialog opened
  /// on ([SoundDialog.openedOn]), unless the instrument's sound is
  /// unavailable, which confirming its own sound retries.
  bool get dialogConfirms {
    final dialog = this.dialog;
    if (dialog == null || dialogSound == null) return false;
    final pick = dialog.ableton?.pick;
    return pick == null ||
        pick != dialog.openedOn ||
        runtime.unavailable.contains(dialog.targetId);
  }

  /// The parameter values [instrument] plays now: its draft, else saved.
  List<double> paramsOf(Instrument instrument) =>
      runtime.drafts[instrument.id] ?? instrument.params;

  /// A copy with the given fields replaced.
  InstrumentsPageState copyWith({
    InstrumentsState? runtime,
    List<SoundGroup>? library,
    AbletonLibrary? Function()? ableton,
    Map<String, List<SoundParameter>>? parameters,
    String? Function()? selectedId,
    SoundDialog? Function()? dialog,
    bool? saving,
    Map<int, int>? held,
    Map<String, String>? deviceNames,
    InstrumentsNotice? notice,
  }) => InstrumentsPageState(
    runtime: runtime ?? this.runtime,
    library: library ?? this.library,
    ableton: ableton != null ? ableton() : this.ableton,
    parameters: parameters ?? this.parameters,
    selectedId: selectedId != null ? selectedId() : this.selectedId,
    dialog: dialog != null ? dialog() : this.dialog,
    saving: saving ?? this.saving,
    held: held ?? this.held,
    deviceNames: deviceNames ?? this.deviceNames,
    notice: notice ?? this.notice,
    noticeSerial: notice != null ? noticeSerial + 1 : noticeSerial,
  );

  @override
  List<Object?> get props => [
    runtime,
    library,
    ableton,
    parameters,
    selectedId,
    dialog,
    saving,
    held,
    deviceNames,
    notice,
    noticeSerial,
  ];
}
