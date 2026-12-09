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

/// The sound dialog (pen `hSy26`, `hRKQL`): adding an instrument, or
/// choosing another sound for one.
class SoundDialog extends Equatable {
  /// Creates a [SoundDialog].
  const new({
    required this.family,
    this.targetId,
    this.choice,
    this.listening = false,
    this.provisionalId,
  });

  /// The instrument whose sound is being chosen, or null when adding.
  final String? targetId;

  /// The family in view.
  final SoundFamily family;

  /// The sound picked, or null before a pick (an unavailable sound's
  /// dialog opens with none).
  final String? choice;

  /// Whether Listen is playing [choice].
  final bool listening;

  /// The instrument Listen added to audition on while adding, removed
  /// again by Cancel and kept by Add instrument.
  final String? provisionalId;

  /// Whether the dialog adds an instrument.
  bool get adding => targetId == null;

  /// The instrument the audition plays on, if any.
  String? get auditionId => targetId ?? provisionalId;

  /// A copy with the given fields replaced.
  SoundDialog copyWith({
    SoundFamily? family,
    String? Function()? choice,
    bool? listening,
    String? Function()? provisionalId,
  }) => SoundDialog(
    targetId: targetId,
    family: family ?? this.family,
    choice: choice != null ? choice() : this.choice,
    listening: listening ?? this.listening,
    provisionalId: provisionalId != null ? provisionalId() : this.provisionalId,
  );

  @override
  List<Object?> get props => [
    targetId,
    family,
    choice,
    listening,
    provisionalId,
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
}

/// The Instruments page's state.
class InstrumentsPageState extends Equatable {
  /// Creates an [InstrumentsPageState].
  const new({
    this.runtime = const InstrumentsState(),
    this.library = const [],
    this.parameters = const {},
    this.selectedId,
    this.dialog,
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

  /// Each sound's three parameters, by sound id.
  final Map<String, List<SoundParameter>> parameters;

  /// The instrument the card shows.
  final String? selectedId;

  /// The open sound dialog, or null.
  final SoundDialog? dialog;

  /// Notes held on the touch keyboard, by pointer.
  final Map<int, int> held;

  /// MIDI device names by id.
  final Map<String, String> deviceNames;

  /// The latest passing message, told once per [noticeSerial].
  final InstrumentsNotice? notice;

  /// Counts [notice]s, so the same message twice is told twice.
  final int noticeSerial;

  /// The instruments in the strip: every definition except the one Listen
  /// added while adding.
  List<Instrument> get instruments => [
    for (final i in runtime.workingCopy.instruments)
      if (i.id != dialog?.provisionalId) i,
  ];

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

  /// The parameter values [instrument] plays now: its draft, else saved.
  List<double> paramsOf(Instrument instrument) =>
      runtime.drafts[instrument.id] ?? instrument.params;

  /// A copy with the given fields replaced.
  InstrumentsPageState copyWith({
    InstrumentsState? runtime,
    List<SoundGroup>? library,
    Map<String, List<SoundParameter>>? parameters,
    String? Function()? selectedId,
    SoundDialog? Function()? dialog,
    Map<int, int>? held,
    Map<String, String>? deviceNames,
    InstrumentsNotice? notice,
  }) => InstrumentsPageState(
    runtime: runtime ?? this.runtime,
    library: library ?? this.library,
    parameters: parameters ?? this.parameters,
    selectedId: selectedId != null ? selectedId() : this.selectedId,
    dialog: dialog != null ? dialog() : this.dialog,
    held: held ?? this.held,
    deviceNames: deviceNames ?? this.deviceNames,
    notice: notice ?? this.notice,
    noticeSerial: notice != null ? noticeSerial + 1 : noticeSerial,
  );

  @override
  List<Object?> get props => [
    runtime,
    library,
    parameters,
    selectedId,
    dialog,
    held,
    deviceNames,
    notice,
    noticeSerial,
  ];
}
