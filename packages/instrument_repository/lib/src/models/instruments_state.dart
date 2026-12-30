import 'package:equatable/equatable.dart';
import 'package:instrument_repository/src/models/instrument.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:instrument_repository/src/models/working_copy.dart';
import 'package:instrument_repository/src/route_compiler.dart';

/// What the instruments page and the other surfaces read: the applied
/// definitions plus everything runtime about them.
class InstrumentsState extends Equatable {
  /// Creates an [InstrumentsState].
  const new({
    this.workingCopy = const InstrumentsWorkingCopy(),
    this.chosenId,
    this.unavailable = const {},
    this.voices = const {},
    this.auditions = const {},
    this.drafts = const {},
    this.deviceDrafts = const {},
    this.problems = const [],
    this.disconnected = const {},
    this.voiceLimit = 32,
    this.voiceLimitReduced = false,
    this.audioFailed = const {},
    this.sustained = const {},
  });

  /// The definitions the engine is driven from.
  final InstrumentsWorkingCopy workingCopy;

  /// The instrument last chosen for the keyboard, or null for none yet; it
  /// may be gone since. [chosen] is the one that plays.
  final String? chosenId;

  /// The instruments the keyboard changes between, in slot order: those a
  /// MIDI device plays that are not a layer.
  List<Instrument> get choices => [
    for (final i in workingCopy.instruments)
      if (i.midi.enabled && !i.midi.layer) i,
  ];

  /// The instruments a MIDI device always plays, in slot order.
  List<Instrument> get layers => [
    for (final i in workingCopy.instruments)
      if (i.midi.enabled && i.midi.layer) i,
  ];

  /// The one of [choices] the keyboard plays: the one last chosen, or the
  /// first when that is none of them. Null when there are none.
  Instrument? get chosen {
    final among = choices;
    for (final i in among) {
      if (i.id == chosenId) return i;
    }
    return among.firstOrNull;
  }

  /// Instruments whose sound this build does not define: the slot is silent
  /// and the definition, routes and mappings are kept.
  final Set<String> unavailable;

  /// Sounding voices per instrument id.
  final Map<String, int> voices;

  /// The sound each auditioning instrument is previewing (not saved): a
  /// patch with its values, or a device sound.
  final Map<String, Sound> auditions;

  /// Parameter drafts per instrument id: audible, not saved.
  final Map<String, List<double>> drafts;

  /// Device sounds with edited parameters per instrument id: audible, not
  /// saved until the definition is written.
  final Map<String, AbletonSound> deviceDrafts;

  /// What the routing table could not carry as defined.
  final List<RouteProblem> problems;

  /// Instruments with MIDI enabled whose device has no open capture
  /// (unplugged, or its port would not open): their MIDI plays nothing until
  /// it is back.
  final Set<String> disconnected;

  /// The sounding-voice limit asked of the engine.
  final int voiceLimit;

  /// Whether late periods lowered [voiceLimit] below its default; the page
  /// offers Restore.
  final bool voiceLimitReduced;

  /// Instruments whose last note the engine could not start (audio not
  /// running, or its event ring full) while their sound is available. A
  /// note that starts, or the repository's `retryAudio`, clears it.
  final Set<String> audioFailed;

  /// Instruments a sustain contributor holds: one Dart owns (a pedal or a
  /// control), or one the engine took from the MIDI device (its CC64).
  final Set<String> sustained;

  /// This state with the named fields replaced.
  InstrumentsState copyWith({
    InstrumentsWorkingCopy? workingCopy,
    String? Function()? chosenId,
    Set<String>? unavailable,
    Map<String, int>? voices,
    Map<String, Sound>? auditions,
    Map<String, List<double>>? drafts,
    Map<String, AbletonSound>? deviceDrafts,
    List<RouteProblem>? problems,
    Set<String>? disconnected,
    int? voiceLimit,
    bool? voiceLimitReduced,
    Set<String>? audioFailed,
    Set<String>? sustained,
  }) => InstrumentsState(
    workingCopy: workingCopy ?? this.workingCopy,
    chosenId: chosenId != null ? chosenId() : this.chosenId,
    unavailable: unavailable ?? this.unavailable,
    voices: voices ?? this.voices,
    auditions: auditions ?? this.auditions,
    drafts: drafts ?? this.drafts,
    deviceDrafts: deviceDrafts ?? this.deviceDrafts,
    problems: problems ?? this.problems,
    disconnected: disconnected ?? this.disconnected,
    voiceLimit: voiceLimit ?? this.voiceLimit,
    voiceLimitReduced: voiceLimitReduced ?? this.voiceLimitReduced,
    audioFailed: audioFailed ?? this.audioFailed,
    sustained: sustained ?? this.sustained,
  );

  @override
  List<Object?> get props => [
    workingCopy,
    chosenId,
    unavailable,
    voices,
    auditions,
    drafts,
    deviceDrafts,
    problems,
    disconnected,
    voiceLimit,
    voiceLimitReduced,
    audioFailed,
    sustained,
  ];
}
