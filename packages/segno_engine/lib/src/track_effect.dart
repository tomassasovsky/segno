import 'dart:convert';
import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:segno_engine/src/plugin_descriptor.dart';

/// The native `le_fx_type` code for a hosted plugin entry (`LE_FX_PLUGIN`).
/// A chain entry carrying this code plus a `plugin` key is a [PluginEffect];
/// every other code is a [BuiltInEffect].
const int kPluginFxCode = 8;

/// The maximum number of effects one chain can hold. The cap exists only so
/// the audio thread reads a fixed-size, allocation-free array — it is not a
/// CPU limit: the audio path iterates the ACTIVE count, and an unused slot
/// allocates no DSP state.
///
/// Sixty-four because the accepted FX design builds a chain out of RACKS, and
/// one factory rack is about six pedals. Mirrors the native `LE_FX_MAX`,
/// whose own note records what raising it cost.
const int kTrackEffectMax = 64;

/// The number of normalized (`0..1`) parameter cells each chain entry carries.
/// Mirrors the native `LE_FX_PARAMS`. A type uses the first
/// `type.params.length` of them; the rest stay 0 (see [canonicalEffectParams]).
///
/// Thirty-two since the Looper X kinds (#887 part 4): each carries its generic
/// module's whole parameter set, and the four-band EQ alone has fourteen.
const int kTrackEffectParams = 32;

/// Moves [params] saved with a [type]'s shorter list of choices onto today's:
/// the Slicer's 17 patterns and the Room reverb's 16 rooms kept their
/// positions when the lists grew to 20 and 19.
void _rescaleChoices(TrackEffectType type, List<double> params) {
  final (index, from, to) = switch (type) {
    TrackEffectType.slicer => (0, 16, 19),
    TrackEffectType.roomVerb => (2, 15, 18),
    _ => (-1, 0, 0),
  };
  if (index < 0 || index >= params.length || !params[index].isFinite) return;
  params[index] = (params[index].clamp(0.0, 1.0) * from).round() / to;
}

/// The [kTrackEffectParams] cells an entry of [type] holds for [params]: the
/// given values for the parameters the type uses, its defaults for any the
/// list does not reach, and 0 past them.
///
/// Every [BuiltInEffect] holds its parameters in this shape, so two entries
/// that sound the same compare equal however their lists were built, and a
/// list saved by a narrower build (or trimmed by [BuiltInEffect.toJson])
/// decodes to the same entry.
List<double> canonicalEffectParams(TrackEffectType type, List<double>? params) {
  assert(
    params == null || params.length <= kTrackEffectParams,
    'an entry holds at most $kTrackEffectParams parameter cells',
  );
  final defaults = type.defaultParams;
  if (params == null) return defaults; // already canonical and unmodifiable
  final count = type.params.length;
  return List<double>.unmodifiable([
    for (var i = 0; i < kTrackEffectParams; i++)
      if (i >= count)
        0.0
      else if (i < params.length)
        params[i]
      else
        defaults[i],
  ]);
}

/// The ceiling of a chain entry's own level, [FxChannels.level]: `4.0`, about
/// +12 dB, the top of a factory rack's level. Mirrors the native
/// `LE_FX_LEVEL_MAX`.
const double kFxLevelMax = 4;

/// How one chain entry takes the pair it is handed (slice 3e) — the accepted
/// design's rack input choice, and a single effect's "Effect input".
enum FxChannelInput {
  /// The default: left and right as they arrive.
  stereo,

  /// The incoming left on both sides.
  left,

  /// The incoming right on both sides.
  right,

  /// Their average on both sides.
  monoSum;

  /// Maps an omitted value to [stereo] and rejects an invalid explicit value.
  static FxChannelInput fromWireName(Object? raw) {
    if (raw == null) return FxChannelInput.stereo;
    for (final v in values) {
      if (v.name == raw) return v;
    }
    throw const FormatException('invalid effect channel input');
  }
}

/// How one chain entry hands its result on. [stereo] keeps what the effects
/// made and the placement is a Balance; [mono] averages them and the placement
/// is a Pan.
enum FxChannelOutput {
  /// The default.
  stereo,

  /// Averaged to mono and placed.
  mono;

  /// Maps an omitted value to [stereo] and rejects an invalid explicit value.
  static FxChannelOutput fromWireName(Object? raw) {
    if (raw == null) return FxChannelOutput.stereo;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    throw const FormatException('invalid effect channel output');
  }
}

/// One chain entry's channel handling and level (slice 3e).
///
/// The accepted design puts these around each instance: the [input] choice
/// before its effects, the [output] choice and then the [level] after them.
/// [placement] is a Balance when [output] is stereo and a Pan when it is mono,
/// on the one unity-centre law the lanes, monitors and output buses use — so
/// [defaults] is bit-identical to no channel handling at all, and is omitted
/// from a persisted entry.
@immutable
final class FxChannels {
  /// Creates an [FxChannels].
  const new({
    this.input = FxChannelInput.stereo,
    this.output = FxChannelOutput.stereo,
    this.placement = 0,
    this.level = 1,
  });

  /// Rebuilds an [FxChannels] from its [toJson] map. Omitted fields use their
  /// defaults; invalid explicit fields reject the saved chain.
  factory fromJson(Map<String, dynamic> json) {
    final placement = json['placement'];
    final level = json['level'];
    if ((json.containsKey('input') && json['input'] == null) ||
        (json.containsKey('output') && json['output'] == null) ||
        (json.containsKey('placement') &&
            (placement is! num ||
                !placement.isFinite ||
                placement < -1 ||
                placement > 1)) ||
        (json.containsKey('level') &&
            (level is! num ||
                !level.isFinite ||
                level < 0 ||
                level > kFxLevelMax))) {
      throw const FormatException('invalid effect channels');
    }
    return FxChannels(
      input: FxChannelInput.fromWireName(json['input']),
      output: FxChannelOutput.fromWireName(json['output']),
      placement: placement is num ? placement.toDouble() : 0,
      level: level is num ? level.toDouble() : 1,
    );
  }

  /// Stereo in, stereo out, centre, unity — what an untouched entry carries.
  static const FxChannels defaults = FxChannels();

  /// What the entry's effects are handed.
  final FxChannelInput input;

  /// How the entry hands its result on.
  final FxChannelOutput output;

  /// Balance (stereo out) or Pan (mono out), `-1..1`, centre `0`.
  final double placement;

  /// The entry's own gain, applied last: `0..kFxLevelMax`, unity `1`.
  final double level;

  /// Whether this is [defaults] — the shape the engine reads as "nothing to
  /// do" and the wire omits.
  bool get isDefault => this == defaults;

  /// Returns a copy with the given fields replaced.
  FxChannels copyWith({
    FxChannelInput? input,
    FxChannelOutput? output,
    double? placement,
    double? level,
  }) => FxChannels(
    input: input ?? this.input,
    output: output ?? this.output,
    placement: placement ?? this.placement,
    level: level ?? this.level,
  );

  /// A JSON-friendly map for persistence.
  Map<String, dynamic> toJson() => {
    'input': input.name,
    'output': output.name,
    'placement': placement,
    'level': level,
  };

  @override
  bool operator ==(Object other) =>
      other is FxChannels &&
      other.input == input &&
      other.output == output &&
      other.placement == placement &&
      other.level == level;

  @override
  int get hashCode => Object.hash(input, output, placement, level);
}

/// The rack a chain entry belongs to.
///
/// The accepted design's chain is built out of RACKS — named groups of pedals
/// that the player adds, renames, reorders and removes as one thing. This
/// engine's chain is a flat run of entries, so the grouping rides the entries:
/// every module of one rack carries the same [id], and a run of entries
/// sharing an [id] IS that rack.
///
/// Denormalised on purpose. The chain crosses four persistence boundaries (a
/// session file, a performance arm snapshot, the settings store and the
/// repository's own maps) as one encoded list, and a field on the entry rides
/// all of them for free. A rename rewrites every module of the rack; that is
/// cheaper than a second structure that could fall out of step with the chain
/// it describes.
///
/// A `null` rack means a standalone single effect, which the accepted design
/// offers beside the racks and which is edited in its own direct editor.
@immutable
final class FxRack {
  /// Creates an [FxRack].
  const new({
    required this.id,
    required this.name,
    this.art,
    this.bypassed = false,
  });

  /// Rebuilds an [FxRack] from [toJson] output, or `null` when the map does
  /// not carry the two fields that make a rack addressable.
  static FxRack? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    if (id is! String || id.isEmpty || name is! String) return null;
    final art = json['art'];
    return FxRack(
      id: id,
      name: name,
      art: art is String ? art : null,
      bypassed: json['bypassed'] == true,
    );
  }

  /// The rack's identity, shared by every module in it and unique within its
  /// chain. Minted when the rack is added and never rewritten, so a rename or
  /// a reorder leaves every binding that names this rack still pointing at it.
  final String id;

  /// The rack's name, which the player can change. Starts as the preset's own
  /// name; renaming it never touches the saved preset it came from.
  final String name;

  /// The catalogue artwork slug the card draws, or `null` when there is none.
  ///
  /// A plain string rather than a catalogue type: this package knows nothing
  /// about the asset catalogue, and a slug whose artwork has since gone simply
  /// draws nothing.
  final String? art;

  /// Whether the rack is switched off as a whole (#1711).
  ///
  /// A bypassed rack passes its input through untouched, and each of its
  /// modules keeps its own `enabled` bit, so switching the rack back on
  /// restores every pedal as it was. The engine never sees this flag: the
  /// repository hands it each module's effective state, its own bit with the
  /// rack's switch applied.
  final bool bypassed;

  /// Returns a copy with the given fields replaced.
  FxRack copyWith({String? id, String? name, String? art, bool? bypassed}) =>
      FxRack(
        id: id ?? this.id,
        name: name ?? this.name,
        art: art ?? this.art,
        bypassed: bypassed ?? this.bypassed,
      );

  /// A JSON-friendly map for persistence.
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (art != null) 'art': art,
    if (bypassed) 'bypassed': true,
  };

  @override
  bool operator ==(Object other) =>
      other is FxRack &&
      other.id == id &&
      other.name == name &&
      other.art == art &&
      other.bypassed == bypassed;

  @override
  int get hashCode => Object.hash(id, name, art, bypassed);
}

/// Which of the Dub Rack's two parallel paths a rack entry runs on (#1430),
/// as the native `le_fx_rack_edge` path bits.
///
/// A run of path entries inside one rack is a parallel section: both paths
/// start from the pair the section is handed, each runs its own entries in
/// chain order, and the section hands on A(m) times the [amb] path plus D(m)
/// times the [dub] path, m being the section's Amb-Verb's Amb-Dub Mix.
enum FxRackPath {
  /// On no path: in series, as every other entry.
  none(0),

  /// The Dub path (the Doubler, the Dub Delay and the Dub-Verb).
  dub(4),

  /// The Amb path (the Amb-Verb).
  amb(8);

  new(this.bits);

  /// The native bits.
  final int bits;

  /// The path whose name is [name], or [none] for anything else.
  static FxRackPath fromWireName(Object? name) =>
      values.where((p) => p.name == name).firstOrNull ?? none;
}

/// Where one chain entry sits relative to the loop player.
///
/// The chain is ordered [pre] entries first, then [post] entries, so the split
/// is a single boundary index — the count of leading [pre] entries — and that
/// is the only thing the native engine is told (`a_fx_pre_count`).
///
/// - [pre]: the entry belongs to what the take plays back. On a hardware
///   input it is copied onto the lane at record; on a lane it is rendered from
///   the dry original and engaged at a loop boundary, so a track Stop stops
///   its tail with the recording.
/// - [post]: the entry runs downstream of the loop player, so a track Stop
///   leaves its tail to drain.
///
/// [post] is the wire default and is omitted from a persisted entry; a live
/// input's new entries are created [pre] by the surface that adds them, not by
/// this model.
enum FxPlacement {
  /// Recorded into the loop: part of the take's playable representation.
  pre,

  /// Downstream of the player: can ring after Stop.
  post;

  /// The canonical wire name.
  String get wireName => name;

  /// Maps an omitted value to [post] and rejects an invalid explicit value.
  static FxPlacement fromWireName(Object? raw) {
    if (raw == null) return FxPlacement.post;
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    throw const FormatException('invalid effect placement');
  }
}

/// The number of leading [FxPlacement.pre] entries in [chain].
///
/// Every chain that has crossed a repository write is partitioned pre-first,
/// so this is the whole split. A chain that is not partitioned (only reachable
/// from a hand-built list in a test) counts its leading run and nothing more,
/// which is exactly what the engine would see.
int fxPreCount(List<TrackEffect> chain) {
  var n = 0;
  while (n < chain.length && chain[n].placement == FxPlacement.pre) {
    n++;
  }
  return n;
}

/// A built-in effect type. The integer [code] matches the native
/// `le_fx_type` enum, and each type interprets its [kTrackEffectParams]
/// normalized parameters differently (see [params]).
enum TrackEffectType {
  /// The entry is bypassed.
  none(0, 'None'),

  /// Soft-clipping overdrive.
  drive(1, 'Drive'),

  /// Resonant low-pass filter.
  filter(2, 'Filter'),

  /// Feedback delay.
  delay(3, 'Delay'),

  /// Sine-LFO amplitude modulation.
  tremolo(4, 'Tremolo'),

  /// Pitch-shift octaver — shifts up or down, by octaves or smaller intervals.
  octaver(5, 'Octaver'),

  /// Tape-style echo with damped, smearing repeats.
  echo(6, 'Echo'),

  /// Schroeder/Freeverb room reverb — a dense, smooth decaying tail. Spreads a
  /// mono source into a stereo tail across the first two channels of its output
  /// route, so it is best placed last in a chain.
  reverb(7, 'Reverb'),

  /// The Looper X's generic EQ (#887 part 4): low cut, low shelf, two
  /// peaking mids, high shelf, air shelf and high cut. A factory rack exposes
  /// a subset of its fifteen parameters.
  eq(9, 'EQ'),

  /// The Looper X's compressor (#887 part 5): threshold, ratio, attack,
  /// release and make-up. Feed-forward and stereo-linked, hard knee.
  compressor(10, 'Compressor'),

  /// The Looper X's transient shaper (#887 part 5): attack, attack length
  /// and sustain, each neutral at 50 %.
  transient(11, 'Transient'),

  /// The Looper X's high-pass gate (#887 part 5): a 12 dB/octave high-pass,
  /// then a gate keyed on what it passes.
  hpGate(12, 'HP / Gate'),

  /// The Looper X's doubler (#887 part 6, SEG-130): one copy a side at a
  /// random delay redrawn every 125 to 187.5 ms, up to the separation's
  /// longest delay.
  doubler(13, 'Doubler'),

  /// The Looper X's chorus (#887 part 6): one triangle-modulated voice per
  /// channel, low-passed, mixed with the dry signal.
  chorus(14, 'Chorus'),

  /// The Looper X's wah (#887 part 6): a resonant band-pass swept by the
  /// pedal.
  wah(15, 'Wah'),

  /// The Looper X's Overdrive, matched to its output (SEG-120): the
  /// Guitar Rack's OvDrive, and the Lo-Fi Rack's Distort at +4.08 dB.
  overdrive(16, 'Overdrive'),

  /// An amp simulator (#887 part 7): an asymmetric curve, then the 4x12"
  /// cabinet; fit to the Phase 0 amp captures. No factory rack builds it
  /// since #1737 and #1743 (the Lo-Fi Distort is the Overdrive, the Studio
  /// Dist the Amp); chains saved with it keep it.
  distortion(17, 'Distortion'),

  /// The Looper X's vinyl (SEG-206): a drive, a band filter and a limiter,
  /// over a noise bed that follows the input.
  vinyl(18, 'Vinyl'),

  /// The Looper X's degrade (#887 part 7): sample-rate reduction, filtered
  /// and mixed with the dry signal.
  degrade(19, 'Degrade'),

  /// The Looper X's low-pass filter (#887 part 7): resonant, 12 dB/octave.
  lpf(20, 'LPF'),

  /// The Looper X's spring reverb (#887 part 8), matched to the Guitar
  /// Rack's captures (SEG-122).
  spring(21, 'Spring reverb'),

  /// The Looper X's Dub-Verb (#1430): the room reverb's kernel at the Dub
  /// Rack's settings, with a decay and a volume; matched to the Dub Rack's
  /// captures (SEG-131).
  dubVerb(22, 'Dub reverb'),

  /// The Looper X's Amb-Verb (#1430): the room reverb's kernel at the Dub
  /// Rack's settings for its ambience; its third parameter is the Dub Rack's
  /// Amb-Dub Mix, which sets the rack's parallel paths. Matched to the Dub
  /// Rack's captures (SEG-131).
  ambVerb(23, 'Ambience'),

  /// The Looper X's Whammy, sample for sample (SEG-132): one octave voice a
  /// side, fully wet, the pitch moving with the pedal from 20 % up to the
  /// whole range.
  whammy(24, 'Whammy'),

  /// The Looper X's Pumper (#887 part 10): a duck on every note value at the
  /// song tempo, of the Rhythmic Rack's measured shape.
  pumper(25, 'Pumper'),

  /// The Looper X's Slicer (#887 part 10): a pattern of live and replayed
  /// slices on the beat, fit to the Rhythmic Rack's. The list stops at
  /// <<<<: the Looper X's three Fd patterns after it are not modelled.
  slicer(26, 'Slicer'),

  /// The Looper X's delay (#887 part 10): a note value at the song tempo,
  /// its voicings and stereo timings fit to the captures, on a line of up
  /// to 4 s.
  modeDelay(27, 'Mode delay'),

  /// The Looper X's Dual Octaver, matching its output (SEG-207): Octave 1
  /// one octave down, or up in high mode, Octave 2 two, mixed equal-power.
  dualOctaver(28, 'Dual octaver'),

  /// The Looper X's Amp with its cabinets, matched to its output
  /// (SEG-120): drive, Bass, Treble, Modern, twelve cabinets, and the
  /// voicing (the Guitar Rack's Amp or the Studio Rack's Dist).
  ampCab(29, 'Amp'),

  /// The Looper X's Mod pedal (#887 part 13), fit to the captures: the
  /// chorus, a phaser, a flanger and a square tremolo, one at a time.
  mod(30, 'Modulation'),

  /// The Looper X's Reverb (#1476), matched to its captures (SEG-122), with
  /// four modes (HALL, STADIUM, ROOM, BOX) and Bright, and
  /// the Drum Rack's twelve ER rooms with Lo/Hi, Tail/ER and Density.
  roomVerb(31, 'Room reverb'),

  /// The Looper X's Smart Tune, sample for sample (SEG-132): a voice retuned
  /// to the nearest note of a scale, gliding there at its speed.
  smartTune(32, 'Smart Tune'),

  /// The Looper X's Studio Rack Pitch Shift, sample for sample (SEG-135):
  /// the Whammy's octave voice a side, the shift gliding to its setting, the
  /// mix equal-power.
  studioPitch(33, 'Studio pitch shift'),

  /// The Looper X's Vocal Rack Pitch Shift, sample for sample (SEG-208): a
  /// read head moving along a short line at the shift's rate, splicing whole
  /// periods of the sound away.
  vocalPitch(34, 'Vocal pitch shift'),

  /// The Looper X Vocal Tuner Rack's Harmonizer (SEG-85): one or two voices
  /// sung with the input, in a key or on a chord. It follows the sung note,
  /// which the Looper X stops doing shortly after the effect loads.
  harmonizer(35, 'Harmonizer'),

  /// A plain level, -12 to 12 dB (SEG-285).
  volume(36, 'Volume');

  new(this.code, this.label);

  /// The native `le_fx_type` integer.
  final int code;

  /// A short human-readable name for menus.
  final String label;

  /// Maps a native `le_fx_type` integer back to a [TrackEffectType]; unknown
  /// values fall back to [TrackEffectType.none].
  static TrackEffectType fromCode(int code) =>
      values.firstWhere((t) => t.code == code, orElse: () => none);

  /// This type's parameters, in order: a copy of the engine's descriptor table
  /// (`le_fx_param_info`, the `LE_FX_*_PARAMS` rows in `engine_fx.c`), with
  /// the same order and values. The list length is the number of parameters
  /// the type uses (`<=` [kTrackEffectParams]).
  ///
  /// The table is copied rather than read over FFI so widgets and binding
  /// labels can read it synchronously, with or without the native library.
  /// `fx_param_info_native_test.dart` compares this copy with the engine
  /// field by field.
  List<FxParamInfo> get params => switch (this) {
    TrackEffectType.none => const [],
    TrackEffectType.drive => const [
      // tanh pre-gain 1 + 29 v
      FxParamInfo(
        key: 'drive',
        unit: FxParamUnit.times,
        atMin: 1,
        atMax: 30,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'level',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.8,
      ),
    ],
    TrackEffectType.filter => const [
      // 20 * 900^v Hz, clamped to 0.45 x the sample rate
      FxParamInfo(
        key: 'cutoff',
        unit: FxParamUnit.hz,
        atMin: 20,
        atMax: 18000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'resonance',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.2,
      ),
    ],
    TrackEffectType.delay => const [
      FxParamInfo(
        key: 'time',
        unit: FxParamUnit.ms,
        atMin: 0,
        atMax: 1000,
        defaultValue: 0.35,
      ),
      FxParamInfo(
        key: 'feedback',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 95,
        defaultValue: 0.35,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.35,
      ),
    ],
    TrackEffectType.tremolo => const [
      FxParamInfo(
        key: 'rate',
        unit: FxParamUnit.hz,
        atMin: 0.1,
        atMax: 12,
        defaultValue: 0.3,
      ),
      FxParamInfo(
        key: 'depth',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.7,
      ),
    ],
    TrackEffectType.octaver => const [
      // Whole semitones across +-2 octaves, unison at the centre position.
      FxParamInfo(
        key: 'shift',
        unit: FxParamUnit.semitones,
        steps: 49,
        atMin: -24,
        atMax: 24,
        defaultValue: 0.25,
      ),
      FxParamInfo(
        key: 'tone',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      // Position 0 = phase vocoder, 1 = PSOLA.
      FxParamInfo(
        key: 'mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      // Position 0 = formants held where they are, 1 = moved with the
      // pitch. The phase vocoder only: PSOLA's grains hold them.
      FxParamInfo(
        key: 'formants',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
    ],
    TrackEffectType.echo => const [
      FxParamInfo(
        key: 'time',
        unit: FxParamUnit.ms,
        atMin: 0,
        atMax: 1000,
        defaultValue: 0.45,
      ),
      FxParamInfo(
        key: 'feedback',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 97,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.35,
      ),
    ],
    // The Looper X's own controls, on its ranges (engine_fx.c). As shelves
    // the outer bands apply +-12 dB and Q 0.4..2 from these rows. Ed's
    // 4-band EQ's defaults.
    TrackEffectType.eq => const [
      FxParamInfo(
        key: 'low_cut',
        unit: FxParamUnit.hz,
        atMin: 20,
        atMax: 8000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.21,
      ),
      FxParamInfo(
        key: 'low_gain',
        unit: FxParamUnit.db,
        atMin: -18,
        atMax: 18,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'low_freq',
        unit: FxParamUnit.hz,
        atMin: 20,
        atMax: 1000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.384476,
      ),
      FxParamInfo(
        key: 'low_q',
        unit: FxParamUnit.q,
        atMin: 0.4,
        atMax: 10,
        curve: FxParamCurve.exponential,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'lo_mid_gain',
        unit: FxParamUnit.db,
        atMin: -18,
        atMax: 18,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'lo_mid_freq',
        unit: FxParamUnit.hz,
        atMin: 40,
        atMax: 8000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.17575,
      ),
      FxParamInfo(
        key: 'lo_mid_q',
        unit: FxParamUnit.q,
        atMin: 0.4,
        atMax: 10,
        curve: FxParamCurve.exponential,
        defaultValue: 0.174,
      ),
      FxParamInfo(
        key: 'hi_mid_gain',
        unit: FxParamUnit.db,
        atMin: -18,
        atMax: 18,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'hi_mid_freq',
        unit: FxParamUnit.hz,
        atMin: 120,
        atMax: 16000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.66058,
      ),
      FxParamInfo(
        key: 'hi_mid_q',
        unit: FxParamUnit.q,
        atMin: 0.4,
        atMax: 10,
        curve: FxParamCurve.exponential,
        defaultValue: 0.15557,
      ),
      FxParamInfo(
        key: 'high_gain',
        unit: FxParamUnit.db,
        atMin: -18,
        atMax: 18,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'high_freq',
        unit: FxParamUnit.hz,
        atMin: 1200,
        atMax: 20000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5278,
      ),
      FxParamInfo(
        key: 'high_q',
        unit: FxParamUnit.q,
        atMin: 0.4,
        atMax: 10,
        curve: FxParamCurve.exponential,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'high_cut',
        unit: FxParamUnit.hz,
        atMin: 120,
        atMax: 20000,
        curve: FxParamCurve.exponential,
        defaultValue: 1,
      ),
      // Position 0 = low and high shelves and no cuts, 1 = four bells and
      // both cuts, 2 = four bells and no cuts.
      FxParamInfo(
        key: 'layout',
        unit: FxParamUnit.choice,
        steps: 3,
        atMin: 0,
        atMax: 2,
        defaultValue: 0.5,
      ),
      // The Dub Rack's Mid Freq: not heard, and written with the hi mid gain.
      FxParamInfo(
        key: 'dub_mid_freq',
        unit: FxParamUnit.hz,
        atMin: 120,
        atMax: 16000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5,
        heard: false,
      ),
    ],
    // The Looper X's controls, on its ranges and tapers; the ratio's is its
    // own reciprocal taper. The make-up is its 0..30 dB control, which
    // applies 0 to 21.08 dB. Ed's Rack's defaults.
    TrackEffectType.compressor => const [
      FxParamInfo(
        key: 'threshold',
        unit: FxParamUnit.db,
        atMin: 0,
        atMax: -60,
        defaultValue: 0.35,
      ),
      FxParamInfo(
        key: 'ratio',
        unit: FxParamUnit.ratio,
        atMin: 1,
        atMax: 100,
        curve: FxParamCurve.reciprocal,
        defaultValue: 0.76,
      ),
      FxParamInfo(
        key: 'attack',
        unit: FxParamUnit.ms,
        atMin: 0.1,
        atMax: 300,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'release',
        unit: FxParamUnit.ms,
        atMin: 10,
        atMax: 4000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'makeup',
        unit: FxParamUnit.db,
        atMin: 0,
        atMax: 30,
        defaultValue: 0.06,
      ),
    ],
    // Shown as the Looper X shows them; what each percent does is measured
    // (#891).
    TrackEffectType.transient => const [
      FxParamInfo(
        key: 'attack',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'attack_length',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'sustain',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
    ],
    // The Looper X's high-pass control, off at its lowest, and its gate's
    // threshold and release (the time to fall 20 dB). The Vocal Rack's
    // defaults: the high-pass off, the gate at -120 dB. The detector is
    // segno's (#1644): off, the gate keys on each sample's level, as the
    // Looper X's does.
    TrackEffectType.hpGate => const [
      FxParamInfo(
        key: 'highpass',
        unit: FxParamUnit.hz,
        atMin: 1,
        atMax: 1000,
        curve: FxParamCurve.exponential,
        defaultValue: 0,
        off: FxParamOff.atMin,
      ),
      FxParamInfo(
        key: 'gate_threshold',
        unit: FxParamUnit.db,
        atMin: -120,
        atMax: 0,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'gate_release',
        unit: FxParamUnit.ms,
        atMin: 1,
        atMax: 3000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.25,
      ),
      FxParamInfo(
        key: 'gate_detector',
        unit: FxParamUnit.ms,
        atMin: 0.5,
        atMax: 100,
        curve: FxParamCurve.exponential,
        defaultValue: 0,
        off: FxParamOff.atMin,
      ),
    ],
    // Shown as the Looper X shows them. The doubler's and the wah's percents
    // are the Looper X's own controls (SEG-130); the chorus's are measured on
    // the Guitar Rack's at 0, 25, 50, 75 and 100 % (#891). The Dub Rack's
    // doubler, Ed's chorus and Ed's wah defaults.
    TrackEffectType.doubler => const [
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'separation',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
    ],
    TrackEffectType.chorus => const [
      FxParamInfo(
        key: 'rate',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.45,
      ),
      FxParamInfo(
        key: 'depth',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.21,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
    ],
    // The Looper X's Mod (#891): Rate, Depth and Mix, each measured at 0,
    // 25, 50, 75 and 100 % in every mode, and the mode (CHORUS, PHASER,
    // FLANGER, Tremolo).
    TrackEffectType.mod => const [
      FxParamInfo(
        key: 'rate',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'depth',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mod_mode',
        unit: FxParamUnit.choice,
        steps: 4,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
    ],
    TrackEffectType.wah => const [
      FxParamInfo(
        key: 'pedal',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.619,
      ),
    ],
    // The Looper X's OvDrive (SEG-120): its drive and tone knobs. The level
    // is a gain after it, 0 dB at setting 0; the Lo-Fi Rack's Distort is
    // this at +4.08 dB (#1737). Ed's
    // Rack's defaults.
    TrackEffectType.overdrive => const [
      FxParamInfo(
        key: 'drive',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.09,
      ),
      FxParamInfo(
        key: 'tone',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'level',
        unit: FxParamUnit.db,
        atMin: 0,
        atMax: 12,
        defaultValue: 0,
      ),
    ],
    // Drive and tone 0 to 100 %; the drive's law is fit to the amp captures
    // and was checked against the Studio Rack's Dist (#1731), the tone is a
    // 2 kHz shelf. Drive 20 % by default.
    TrackEffectType.distortion => const [
      FxParamInfo(
        key: 'drive',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.2,
      ),
      FxParamInfo(
        key: 'tone',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
    ],
    // The Looper X's ranges and tapers, fit to its captures (#1445). The
    // Lo-Fi Rack's defaults.
    TrackEffectType.vinyl => const [
      FxParamInfo(
        key: 'drive',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.4,
      ),
      FxParamInfo(
        key: 'frequency',
        unit: FxParamUnit.hz,
        atMin: 50,
        atMax: 5000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.35,
      ),
      FxParamInfo(
        key: 'noise',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.3,
      ),
      FxParamInfo(
        key: 'noise_tone',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.9,
      ),
    ],
    TrackEffectType.degrade => const [
      FxParamInfo(
        key: 'frequency',
        unit: FxParamUnit.hz,
        atMin: 500,
        atMax: 50000,
        curve: FxParamCurve.exponential,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'filter',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
    ],
    // The Lo-Fi and Rhythmic racks' LPF, matching the Looper X's (SEG-123).
    // The cutoff is off at the top of its range (a fresh filter is
    // transparent, though the Looper X's default resonance is 100 %).
    TrackEffectType.lpf => const [
      FxParamInfo(
        key: 'cutoff',
        unit: FxParamUnit.hz,
        atMin: 20,
        atMax: 20000,
        curve: FxParamCurve.exponential,
        defaultValue: 1,
        off: FxParamOff.atMax,
      ),
      FxParamInfo(
        key: 'resonance',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
      // The Rhythmic Rack's LFO over the cutoff (#891): its depth (0 keeps
      // the cutoff still, as the Lo-Fi Rack's is) and its rate, a note value
      // (8/4, 6/4, 5/4, 4/4, 3/4, 1/1T, 1/2, 1/4D, 1/2T, 1/4, 1/8D, 1/4T,
      // 1/8, 1/16D, 1/8T, 1/16).
      FxParamInfo(
        key: 'lfo_depth',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'lfo_rate',
        unit: FxParamUnit.choice,
        steps: 16,
        atMin: 0,
        atMax: 1,
        defaultValue: 0.4,
      ),
      // The rate by note or by time, and the sweeps a second (SEG-218), at
      // first the note's: 1/2 at 120 BPM.
      FxParamInfo(
        key: 'lfo_time_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'lfo_hz',
        unit: FxParamUnit.hz,
        atMin: 0.05,
        atMax: 30,
        curve: FxParamCurve.exponential,
        defaultValue: 0.4683078,
      ),
    ],
    // Fit to the Guitar Rack's Spring (#891); the Looper X's ranges.
    TrackEffectType.spring => const [
      FxParamInfo(
        key: 'time',
        unit: FxParamUnit.seconds,
        atMin: 1,
        atMax: 10,
        curve: FxParamCurve.exponential,
        defaultValue: 0.30103,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
    ],
    // The Looper X's Reverb (#891 s6rev, s8): the length (its reverb-time
    // display), the mix, the room (HALL, STADIUM, ROOM, BOX, then the Drum
    // Rack's ER rooms BOOTH to VINTAGE 2), Bright (the modes'), Lo/Hi, Tail/ER
    // and Density (the ER rooms'). Every control measured at three or more
    // settings.
    TrackEffectType.roomVerb => const [
      FxParamInfo(
        key: 'length',
        unit: FxParamUnit.seconds,
        atMin: 0.45,
        atMax: 144,
        curve: FxParamCurve.reverbTime,
        defaultValue: 0.4,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.15,
      ),
      FxParamInfo(
        key: 'room',
        unit: FxParamUnit.choice,
        steps: 19,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'bright',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.8,
      ),
      FxParamInfo(
        key: 'lo_hi',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'tail_er',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.3,
      ),
      FxParamInfo(
        key: 'density',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
    ],
    // The Dub Rack's Dub-Verb (SEG-131); the Looper X's ranges.
    TrackEffectType.dubVerb => const [
      FxParamInfo(
        key: 'decay',
        unit: FxParamUnit.seconds,
        atMin: 0.45,
        atMax: 144,
        curve: FxParamCurve.reverbTime,
        defaultValue: 0.7,
      ),
      FxParamInfo(
        key: 'volume',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.2,
      ),
    ],
    // The Rhythmic Rack's Pumper, matching the Looper X's (SEG-123): the
    // rate a note value (Bar, the time signature's; 1/2, 1/2T, 1/4, 1/4T,
    // 1/8, 1/8T, 1/16, 1/16T, 1/32, 1/32T), the depth.
    TrackEffectType.pumper => const [
      FxParamInfo(
        key: 'pumper_rate',
        unit: FxParamUnit.choice,
        steps: 11,
        atMin: 0,
        atMax: 1,
        defaultValue: 0.3,
      ),
      FxParamInfo(
        key: 'depth',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.7,
      ),
      // The rate by note or by time, and the ducks a second (SEG-218), at
      // first the note's: 1/4 at 120 BPM.
      FxParamInfo(
        key: 'pumper_time_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'pumper_hz',
        unit: FxParamUnit.hz,
        atMin: 0.05,
        atMax: 30,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5766641,
      ),
    ],
    // The Rhythmic Rack's Slicer, matching the Looper X's (SEG-123): the
    // pattern (AABB, ABCC, AACD, ABC_, A_C_, A_CC, A___C___, ABcccc, AAccdd,
    // AB__dd, AA__dd, ABC<, AB_<, AA_<, A_B_C<, AB<<, <<<<), the step (1/4,
    // 1/4T, 1/8, 1/8T, 1/16, 1/16T, 1/32, 1/32T, 1/64), the mix.
    // The Looper X's delay (SEG-121): the time a note value (1/32, 1/16T,
    // 1/32D, 1/16, 1/8T, 1/16D, 1/8, 1/4T, 1/8D, 1/4, 2/4T, 1/4D, 2/4, 5/8,
    // 3/4, 7/8, 4/4, 5/4, 6/4, 8/4), feedback, mix, and the mode (DIGI,
    // DIGI L/R, DIGI GRV, DAMPED, DAMPED L/R, DAMPED GRV, RESO LO, RES LO
    // L/R, RES LO GRV, RESO HI, RES HI L/R, RES HI GRV).
    TrackEffectType.modeDelay => const [
      FxParamInfo(
        key: 'delay_time',
        unit: FxParamUnit.choice,
        steps: 20,
        atMin: 0,
        atMax: 1,
        defaultValue: 8 / 19,
      ),
      FxParamInfo(
        key: 'feedback',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.2,
      ),
      // The seven racks' twelve modes, then the Drum Rack's and the Dub
      // Rack's own delays.
      FxParamInfo(
        key: 'delay_mode',
        unit: FxParamUnit.choice,
        steps: 14,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      // The Drum Rack's Del Freq, its peak's centre.
      FxParamInfo(
        key: 'delay_freq',
        unit: FxParamUnit.hz,
        atMin: 100,
        atMax: 10000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.25,
      ),
      // The Dub Rack's Del Damp, L/R Ratio, Reso and Res-Freq, at the
      // Looper X's defaults.
      FxParamInfo(
        key: 'damp',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.35,
      ),
      FxParamInfo(
        key: 'lr_ratio',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'reso',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'res_freq',
        unit: FxParamUnit.hz,
        atMin: 100,
        atMax: 10000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.35,
      ),
      // The time by note or in ms, and the ms (SEG-218), at first the
      // note's: 1/8D at 120 BPM.
      FxParamInfo(
        key: 'delay_time_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'delay_ms',
        unit: FxParamUnit.ms,
        atMin: 1,
        atMax: 1000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.8580104,
      ),
    ],
    // The Looper X's Amp (SEG-120): drive, Bass, Treble and Modern, the
    // cabinet (D.I., BRIT, 1x8", 1x12", 2x10", 2x12", 4x10", 4x12", 1x15",
    // BASS, 4x10", RADIO), and the voicing (AMP, STUDIO: the Studio Rack's
    // Dist, which reads the drive alone).
    TrackEffectType.ampCab => const [
      FxParamInfo(
        key: 'drive',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'bass',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'treble',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'modern',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'cabinet',
        unit: FxParamUnit.choice,
        steps: 12,
        atMin: 0,
        atMax: 1,
        defaultValue: 7 / 11,
      ),
      FxParamInfo(
        key: 'voicing',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
    ],
    // Ed's Rack's Dual Octaver (SEG-207): high mode (off, on), Octave 1's
    // level, the mix, Octave 2's level, both levels linear.
    TrackEffectType.dualOctaver => const [
      FxParamInfo(
        key: 'oct_high_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'octave_1_vol',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'octave_2_vol',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0,
      ),
    ],
    TrackEffectType.slicer => const [
      FxParamInfo(
        key: 'slicer_pattern',
        unit: FxParamUnit.choice,
        steps: 20,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'slicer_step',
        unit: FxParamUnit.choice,
        steps: 9,
        atMin: 0,
        atMax: 1,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
      // The step by note or by time, and a step's ms (SEG-218), at first the
      // note's: 1/16 at 120 BPM.
      FxParamInfo(
        key: 'slicer_time_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'slicer_ms',
        unit: FxParamUnit.ms,
        atMin: 10,
        atMax: 990,
        curve: FxParamCurve.exponential,
        defaultValue: 0.5496546,
      ),
    ],
    // The Vocal Tuner's Smart Tune (SEG-132): the speed (32 ms by default,
    // the Looper X's), the scale root C to B, the scale type, the
    // reference, the tracking and the audio type.
    TrackEffectType.smartTune => const [
      FxParamInfo(
        key: 'speed',
        unit: FxParamUnit.ms,
        atMin: 1,
        atMax: 1000,
        curve: FxParamCurve.exponential,
        defaultValue: 0.50171665,
      ),
      FxParamInfo(
        key: 'scale_root',
        unit: FxParamUnit.choice,
        steps: 12,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'scale_type',
        unit: FxParamUnit.choice,
        steps: 14,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'reference',
        unit: FxParamUnit.hz,
        atMin: 420,
        atMax: 460,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'tracking',
        unit: FxParamUnit.choice,
        steps: 5,
        atMin: 0,
        atMax: 1,
        defaultValue: 0.25,
      ),
      FxParamInfo(
        key: 'audio_type',
        unit: FxParamUnit.choice,
        steps: 5,
        atMin: 0,
        atMax: 1,
        defaultValue: 0.5,
      ),
    ],
    // The Guitar Rack's Whammy (SEG-132): the pedal (no shift up to 20 %),
    // and the range (position 0 -12 semitones, 1 +12).
    TrackEffectType.whammy => const [
      FxParamInfo(
        key: 'pedal',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'whammy_range',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
    ],
    // The Studio Rack's Pitch Shift (SEG-135) and the Vocal Rack's
    // (SEG-208): the shift, unison by default, and the mix.
    TrackEffectType.studioPitch || TrackEffectType.vocalPitch => const [
      FxParamInfo(
        key: 'shift',
        unit: FxParamUnit.semitones,
        steps: 25,
        atMin: -12,
        atMax: 12,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 1,
      ),
    ],
    TrackEffectType.volume => const [
      FxParamInfo(
        key: 'volume',
        unit: FxParamUnit.db,
        atMin: -12,
        atMax: 12,
        defaultValue: 0.5,
      ),
    ],
    // The Vocal Tuner Rack's Harmonizer (SEG-85), at the Looper X's ranges
    // and defaults: the mode, key, scale and stereo, the levels, the
    // harmonies' equaliser, seven a voice, then where Auto finds its chord.
    TrackEffectType.harmonizer => const [
      FxParamInfo(
        key: 'harm_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'harm_key',
        unit: FxParamUnit.choice,
        steps: 12,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'harm_scale',
        unit: FxParamUnit.choice,
        steps: 9,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'harm_stereo',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'lead_level',
        unit: FxParamUnit.db,
        atMin: -200,
        atMax: 6,
        curve: FxParamCurve.cubeDb,
        defaultValue: 0.7943282,
      ),
      FxParamInfo(
        key: 'harm_level',
        unit: FxParamUnit.db,
        atMin: -200,
        atMax: 6,
        curve: FxParamCurve.cubeDb,
        defaultValue: 0.7943282,
      ),
      FxParamInfo(
        key: 'low_gain',
        unit: FxParamUnit.db,
        atMin: -12,
        atMax: 12,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'low_freq',
        unit: FxParamUnit.hz,
        atMin: 20,
        atMax: 800,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mid_gain',
        unit: FxParamUnit.db,
        atMin: -12,
        atMax: 12,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mid_freq',
        unit: FxParamUnit.hz,
        atMin: 200,
        atMax: 4000,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'high_gain',
        unit: FxParamUnit.db,
        atMin: -12,
        atMax: 12,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'high_freq',
        unit: FxParamUnit.hz,
        atMin: 1000,
        atMax: 20000,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'voice_1',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'voice_1_interval',
        unit: FxParamUnit.choice,
        steps: 14,
        atMin: 0,
        atMax: 1,
        defaultValue: 3 / 13,
      ),
      FxParamInfo(
        key: 'voice_1_chord_interval',
        unit: FxParamUnit.choice,
        steps: 7,
        atMin: 0,
        atMax: 1,
        defaultValue: 1 / 6,
      ),
      FxParamInfo(
        key: 'voice_1_level',
        unit: FxParamUnit.db,
        atMin: -60,
        atMax: 6,
        defaultValue: 60 / 66,
      ),
      FxParamInfo(
        key: 'voice_1_gender',
        unit: FxParamUnit.percent,
        atMin: -50,
        atMax: 50,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'voice_1_pan',
        unit: FxParamUnit.percent,
        atMin: -100,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'voice_1_delay',
        unit: FxParamUnit.choice,
        steps: 23,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'voice_2',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 1,
      ),
      FxParamInfo(
        key: 'voice_2_interval',
        unit: FxParamUnit.choice,
        steps: 14,
        atMin: 0,
        atMax: 1,
        defaultValue: 5 / 13,
      ),
      FxParamInfo(
        key: 'voice_2_chord_interval',
        unit: FxParamUnit.choice,
        steps: 7,
        atMin: 0,
        atMax: 1,
        defaultValue: 2 / 6,
      ),
      FxParamInfo(
        key: 'voice_2_level',
        unit: FxParamUnit.db,
        atMin: -60,
        atMax: 6,
        defaultValue: 60 / 66,
      ),
      FxParamInfo(
        key: 'voice_2_gender',
        unit: FxParamUnit.percent,
        atMin: -50,
        atMax: 50,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'voice_2_pan',
        unit: FxParamUnit.percent,
        atMin: -100,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'voice_2_delay',
        unit: FxParamUnit.choice,
        steps: 23,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'harm_source',
        unit: FxParamUnit.choice,
        steps: 5,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      // Each voice's delay by note or by time, and the time (SEG-218).
      FxParamInfo(
        key: 'voice_1_delay_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'voice_1_delay_ms',
        unit: FxParamUnit.ms,
        atMin: 0,
        atMax: 2000,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'voice_2_delay_mode',
        unit: FxParamUnit.choice,
        steps: 2,
        atMin: 0,
        atMax: 1,
        defaultValue: 0,
      ),
      FxParamInfo(
        key: 'voice_2_delay_ms',
        unit: FxParamUnit.ms,
        atMin: 0,
        atMax: 2000,
        defaultValue: 0,
      ),
    ],
    // The Dub Rack's Amb-Verb (SEG-131); the Looper X's ranges.
    TrackEffectType.ambVerb => const [
      FxParamInfo(
        key: 'decay',
        unit: FxParamUnit.seconds,
        atMin: 0.45,
        atMax: 144,
        curve: FxParamCurve.reverbTime,
        defaultValue: 0.2,
      ),
      FxParamInfo(
        key: 'volume',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.4,
      ),
      // The Dub Rack's Amb-Dub Mix: the rack's parallel paths read it, the
      // kernel does not.
      FxParamInfo(
        key: 'amb_dub_mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.4,
      ),
    ],
    TrackEffectType.reverb => const [
      // comb feedback 0.70 + 0.28 v; feedback low-pass 0.4 v
      FxParamInfo(
        key: 'size',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'damping',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.5,
      ),
      FxParamInfo(
        key: 'mix',
        unit: FxParamUnit.percent,
        atMin: 0,
        atMax: 100,
        defaultValue: 0.35,
      ),
    ],
  };

  /// The setting each of the [kTrackEffectParams] parameters starts at when
  /// the type is freshly engaged: each descriptor's
  /// [FxParamInfo.defaultValue], then 0 for the parameters the type does not
  /// use. The engine's `le_fx_defaults` reads the same table.
  List<double> get defaultParams => _defaultParams[this]!;

  /// How many choices the list that has grown offers, which an entry is saved
  /// with: a position is saved as a fraction of its list, so an entry saved
  /// with the shorter list has to be read on that one ([_rescaleChoices]).
  /// `null` for a type whose lists never grew.
  int? get _choices => switch (this) {
    TrackEffectType.slicer => 20,
    TrackEffectType.roomVerb => 19,
    _ => null,
  };

  static final Map<TrackEffectType, List<double>> _defaultParams = {
    for (final t in values)
      t: List<double>.unmodifiable([
        for (final p in t.params) p.defaultValue,
        for (var i = t.params.length; i < kTrackEffectParams; i++) 0.0,
      ]),
  };
}

/// The unit a built-in parameter's value is shown in. Mirrors the native
/// `le_fx_param_unit`; [code] is the native value.
enum FxParamUnit {
  /// 0..100 percent (`LE_FX_UNIT_PERCENT`).
  percent(0),

  /// Milliseconds (`LE_FX_UNIT_MS`).
  ms(1),

  /// Hertz (`LE_FX_UNIT_HZ`).
  hz(2),

  /// A pitch interval in semitones (`LE_FX_UNIT_SEMITONES`).
  semitones(3),

  /// A gain factor, shown with "x" (`LE_FX_UNIT_TIMES`).
  times(4),

  /// Named positions; the value is the position (`LE_FX_UNIT_CHOICE`).
  choice(5),

  /// Decibels (`LE_FX_UNIT_DB`).
  db(6),

  /// A filter's Q, a plain number (`LE_FX_UNIT_Q`).
  q(7),

  /// A compression ratio, "n : 1" (`LE_FX_UNIT_RATIO`).
  ratio(8),

  /// Seconds (`LE_FX_UNIT_SECONDS`).
  seconds(9);

  new(this.code);

  /// The native `le_fx_param_unit` value.
  final int code;
}

/// How a built-in parameter's value follows its normalized setting. Mirrors
/// the native `le_fx_param_curve`; [code] is the native value.
enum FxParamCurve {
  /// `atMin + (atMax - atMin) * v` (`LE_FX_CURVE_LINEAR`).
  linear(0),

  /// `atMin * (atMax / atMin) ^ v` (`LE_FX_CURVE_EXPONENTIAL`).
  exponential(1),

  /// `1 / (1 / atMin + (1 / atMax - 1 / atMin) * v)`: the reciprocal is
  /// linear (`LE_FX_CURVE_RECIPROCAL`, the Looper X compressor's ratio).
  reciprocal(2),

  /// `(v + atMin) / (1 - v)`, at most [FxParamInfo.atMax]: the Looper X's
  /// reverb time display (`LE_FX_CURVE_REVERB_TIME`).
  reverbTime(3),

  /// `atMax + 60 log10(v)`, at least [FxParamInfo.atMin]: the decibels of a
  /// level that follows the cube of its setting (`LE_FX_CURVE_CUBE_DB`).
  cubeDb(4);

  new(this.code);

  /// The native `le_fx_param_curve` value.
  final int code;
}

/// Where a built-in parameter turns its effect off (the identity), which a
/// surface reads as Off. Mirrors the native `LE_FX_PARAM_OFF_AT_*` flags.
enum FxParamOff {
  /// Never: every setting does something.
  none,

  /// At setting 0 (an EQ's low cut).
  atMin,

  /// At setting 1 (an EQ's high cut, the low-pass filter's cutoff).
  atMax,
}

/// One built-in effect parameter: what its normalized `0..1` setting means.
/// The Dart copy of the native `le_fx_param_desc`.
///
/// The setting itself lives on the chain entry (see [TrackEffect]); this
/// describes it: a stable [key] the app localizes the name by, the [unit] the
/// value is shown in, the mapping from setting to value ([atMin], [atMax],
/// [curve]), how many positions it snaps to ([steps]) and where a freshly
/// engaged effect starts ([defaultValue]).
@immutable
class FxParamInfo {
  /// Creates an [FxParamInfo].
  const new({
    required this.key,
    required this.unit,
    required this.atMin,
    required this.atMax,
    required this.defaultValue,
    this.steps = 0,
    this.curve = FxParamCurve.linear,
    this.off = FxParamOff.none,
    this.heard = true,
  });

  /// The stable parameter key (`drive`, `cutoff`, `shift`, ...).
  final String key;

  /// The unit [valueAt] returns.
  final FxParamUnit unit;

  /// 0 for a continuous parameter, otherwise the number of positions a
  /// control snaps it to: position k of n stands for setting `k / (n - 1)`.
  /// The kernel reads a choice at its nearest position and every other
  /// parameter as set, so a setting between positions (from a dragged slider
  /// or an expression pedal) plays as set.
  final int steps;

  /// The value at setting 0.
  final double atMin;

  /// The value at setting 1.
  final double atMax;

  /// How the value follows the setting between [atMin] and [atMax].
  final FxParamCurve curve;

  /// The setting a freshly engaged effect starts at.
  final double defaultValue;

  /// Where the parameter turns its effect off (the native
  /// `LE_FX_PARAM_OFF_AT_*` flags).
  final FxParamOff off;

  /// Whether the parameter reaches the sound. One that does not is a
  /// control a rack shows because the Looper X shows it; an effect outside
  /// that rack does not list it.
  final bool heard;

  /// Whether [setting] (clamped to `0..1`) is where the effect is off.
  bool isOffAt(double setting) => switch (off) {
    FxParamOff.none => false,
    FxParamOff.atMin => setting <= 0,
    FxParamOff.atMax => setting >= 1,
  };

  /// Whether the parameter snaps to [steps] positions.
  bool get isStepped => steps > 1;

  /// The value [setting] (clamped to `0..1`) stands for, mapped as the engine
  /// maps it: a choice first takes its nearest position, then [curve] runs
  /// from [atMin] to [atMax].
  double valueAt(double setting) {
    var v = setting.isNaN ? 0.0 : setting.clamp(0.0, 1.0);
    if (unit == FxParamUnit.choice && isStepped) {
      v = positionOf(v) / (steps - 1);
    }
    return switch (curve) {
      FxParamCurve.exponential => atMin * math.pow(atMax / atMin, v),
      FxParamCurve.reciprocal => 1 / (1 / atMin + (1 / atMax - 1 / atMin) * v),
      FxParamCurve.reverbTime =>
        v >= 1 ? atMax : math.min(atMax, (v + atMin) / (1 - v)),
      FxParamCurve.cubeDb =>
        v <= 0 ? atMin : math.max(atMin, atMax + 60 * math.log(v) / math.ln10),
      FxParamCurve.linear => atMin + (atMax - atMin) * v,
    };
  }

  /// The setting (`0..1`) that stands for [value], the inverse of [valueAt]
  /// for a continuous parameter; a value outside the range clamps.
  double settingFor(double value) {
    if (value.isNaN) return 0;
    final x = value.clamp(atMin, atMax);
    final v = switch (curve) {
      FxParamCurve.exponential => math.log(x / atMin) / math.log(atMax / atMin),
      FxParamCurve.reciprocal => (1 / x - 1 / atMin) / (1 / atMax - 1 / atMin),
      FxParamCurve.reverbTime => (x - atMin) / (x + 1),
      FxParamCurve.cubeDb =>
        x <= atMin ? 0.0 : math.pow(10, (x - atMax) / 60).toDouble(),
      FxParamCurve.linear => (x - atMin) / (atMax - atMin),
    };
    return v.isNaN ? 0.0 : v.clamp(0.0, 1.0);
  }

  /// The position (`0..steps-1`) [setting] (clamped to `0..1`) snaps to.
  ///
  /// Throws a [StateError] for a continuous parameter, which has no positions.
  int positionOf(double setting) {
    if (!isStepped) throw StateError('$key is continuous');
    final v = setting.isNaN ? 0.0 : setting.clamp(0.0, 1.0);
    return (v * (steps - 1) + 0.5).floor();
  }

  @override
  bool operator ==(Object other) =>
      other is FxParamInfo &&
      other.key == key &&
      other.unit == unit &&
      other.steps == steps &&
      other.atMin == atMin &&
      other.atMax == atMax &&
      other.curve == curve &&
      other.defaultValue == defaultValue &&
      other.off == off;

  @override
  int get hashCode =>
      Object.hash(key, unit, steps, atMin, atMax, curve, defaultValue, off);

  @override
  String toString() =>
      'FxParamInfo($key, ${unit.name}, steps: $steps, '
      '$atMin..$atMax ${curve.name}, default: $defaultValue)';
}

/// The identity of a hosted plugin in a chain entry: its [format], stable [id]
/// (VST3 TUID / CLAP descriptor id), and packed [version] (for drift
/// detection). This is enough to re-resolve and re-load the plugin from a
/// persisted chain; the variable parameter values and the opaque state blob
/// land in later parts.
@immutable
final class PluginRef {
  /// Creates a [PluginRef].
  const new({required this.format, required this.id, this.version = 0});

  /// Rebuilds a [PluginRef] from its [toJson] map.
  factory fromJson(Map<String, dynamic> json) => PluginRef(
    format: PluginFormat.fromCode((json['format'] as num?)?.toInt() ?? 0),
    id: (json['id'] as String?) ?? '',
    version: (json['version'] as num?)?.toInt() ?? 0,
  );

  /// The plugin format.
  final PluginFormat format;

  /// The stable plugin id (VST3 TUID hex / CLAP descriptor id).
  final String id;

  /// Packed version `major << 16 | minor << 8 | patch`, or `0` if unknown.
  final int version;

  /// A JSON-friendly map for persistence.
  Map<String, dynamic> toJson() => {
    'format': format.code,
    'id': id,
    'version': version,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginRef &&
      other.format == format &&
      other.id == id &&
      other.version == version;

  @override
  int get hashCode => Object.hash(format, id, version);
}

/// One entry in an effects chain — a sealed hierarchy of either a built-in DSP
/// effect ([BuiltInEffect]) or a hosted VST3/CLAP plugin ([PluginEffect]).
///
/// The recording is always dry and every active entry colors playback in
/// order. The same model backs a lane's record-route chain and a hardware
/// input's live-monitor chain. Each entry carries its own [placement], and the
/// chain is stored with every [FxPlacement.pre] entry ahead of every
/// [FxPlacement.post] one.
sealed class TrackEffect {
  /// Const base constructor for the sealed subtypes.
  const new();

  /// Rebuilds a [TrackEffect] from a persisted entry, dual-decoding by shape: a
  /// `LE_FX_PLUGIN` ([kPluginFxCode]) entry carrying a `plugin` key is a
  /// [PluginEffect]; everything else is a [BuiltInEffect]. There is no envelope
  /// — a pre-plugin chain (an array of bare `{type, params}` entries) decodes
  /// unchanged. A plugin entry is NEVER silently dropped to `none`.
  factory fromJson(Map<String, dynamic> json) {
    final code = (json['type'] as num?)?.toInt() ?? 0;
    if (code == kPluginFxCode && json['plugin'] is Map<String, dynamic>) {
      return PluginEffect.fromJson(json);
    }
    return BuiltInEffect.fromJson(json);
  }

  /// The native `le_fx_type` code for this entry.
  int get typeCode;

  /// Where this entry sits relative to the loop player.
  FxPlacement get placement;

  /// This entry's channel handling and level.
  FxChannels get channels;

  /// The rack this entry belongs to, or `null` when it is a standalone single
  /// effect. Every module of one rack carries the same [FxRack.id].
  FxRack? get rack;

  /// What the factory catalogue calls this entry, or `null` when it did not
  /// come from the catalogue.
  ///
  /// One string rather than a name and an artwork path, because the catalogue
  /// maps a module name to both. It is kept because the engine effect an entry
  /// became is not what the player chose: a pedal this build cannot process at
  /// all becomes a passthrough entry, and without its own name it would be
  /// indistinguishable from every other one.
  String? get module;

  /// A JSON-friendly map for persistence (codes, not enum names).
  Map<String, dynamic> toJson();
}

/// A built-in DSP effect: a [type] with its normalized [params].
@immutable
final class BuiltInEffect extends TrackEffect {
  /// Creates a [BuiltInEffect]. [params] defaults to the [type]'s musical
  /// defaults.
  new({
    required this.type,
    List<double>? params,
    this.enabled = true,
    this.slotId,
    this.placement = FxPlacement.post,
    this.channels = FxChannels.defaults,
    this.rack,
    this.module,
    this.presetId,
    this.variant,
    this.rackPath = FxRackPath.none,
    Map<String, double> source = const {},
  }) : params = canonicalEffectParams(type, params),
       source = Map<String, double>.unmodifiable(source);

  /// Rebuilds a [BuiltInEffect] from [toJson] output; unknown codes fall back
  /// to safe defaults. A legacy `stage` key (from the removed pre/post model)
  /// is ignored, so older persisted chains still decode.
  ///
  /// The decoded `params` go through [canonicalEffectParams], like any
  /// other list: a short one takes the type's defaults for the cells it does
  /// not reach, and cells past the type's parameters are dropped. A
  /// missing `enabled` decodes `true` (every pre-FX-v3 entry was audible —
  /// R15's "migration defaults every level to enabled"); a missing `slotId`
  /// stays null for the repository write boundary to mint (A9).
  factory fromJson(Map<String, dynamic> json) {
    final type = TrackEffectType.fromCode((json['type'] as num?)?.toInt() ?? 0);
    // `is`-checks, not casts: a wrong-typed field in a corrupt persisted
    // chain must decode to the default, never throw a TypeError past
    // decodeTrackEffects' FormatException-only catch.
    final rawEnabled = json['enabled'];
    final enabled = rawEnabled is! bool || rawEnabled;
    final rawSlotId = json['slotId'];
    final slotId = rawSlotId is String ? rawSlotId : null;
    if (json.containsKey('placement') && json['placement'] == null) {
      throw const FormatException('invalid effect placement');
    }
    final placement = FxPlacement.fromWireName(json['placement']);
    final rawChannels = json['channels'];
    if (json.containsKey('channels') && rawChannels is! Map<String, dynamic>) {
      throw const FormatException('invalid effect channels');
    }
    final channels = rawChannels is Map<String, dynamic>
        ? FxChannels.fromJson(rawChannels)
        : FxChannels.defaults;
    final rack = FxRack.fromJson(json['rack']);
    final rawModule = json['module'];
    final module = rawModule is String ? rawModule : null;
    final rawPresetId = json['presetId'];
    final presetId = rawPresetId is String ? rawPresetId : null;
    final rawVariant = json['variant'];
    final variant = rawVariant is String ? rawVariant : null;
    final rackPath = FxRackPath.fromWireName(json['rackPath']);
    final rawSource = json['source'];
    final source = <String, double>{
      if (rawSource is Map)
        for (final e in rawSource.entries)
          if (e.key is String && e.value is num)
            e.key as String: (e.value as num).toDouble(),
    };
    final rawParams = json['params'];
    if (rawParams is! List) {
      return BuiltInEffect(
        type: type,
        enabled: enabled,
        slotId: slotId,
        placement: placement,
        channels: channels,
        rack: rack,
        module: module,
        presetId: presetId,
        variant: variant,
        rackPath: rackPath,
        source: source,
      );
    }
    // Cells past the width cannot belong to any type: dropped, as a corrupt
    // or foreign file's extra cells are.
    final decoded = [
      for (final v in rawParams.take(kTrackEffectParams)) (v as num).toDouble(),
    ];
    if (json['choices'] != type._choices) _rescaleChoices(type, decoded);
    return BuiltInEffect(
      type: type,
      params: decoded,
      enabled: enabled,
      slotId: slotId,
      placement: placement,
      channels: channels,
      rack: rack,
      module: module,
      presetId: presetId,
      variant: variant,
      rackPath: rackPath,
      source: source,
    );
  }

  /// The effect type.
  final TrackEffectType type;

  /// The normalized parameter values, in [canonicalEffectParams] shape:
  /// length [kTrackEffectParams], the type's parameters first, 0 after them.
  final List<double> params;

  /// Whether this entry is audible (R16): a disabled entry stays in the chain
  /// with its type and params intact but renders bit-exact passthrough. The
  /// engine receives the flag through the per-slot enable setters, never
  /// through the chain payload.
  final bool enabled;

  /// The entry's stable per-slot identity (A9), minted by the repository write
  /// boundary and never reused within a session; `null` until minted. Pure
  /// Dart-side passthrough — the C engine never parses it.
  final String? slotId;

  @override
  final FxPlacement placement;

  @override
  final FxChannels channels;

  @override
  final FxRack? rack;

  @override
  final String? module;

  /// The id of the factory preset this entry was built from, or `null` when
  /// it did not come from one.
  final String? presetId;

  /// The rack family whose variant of [module] this entry was built as
  /// (`'Dub Rack'`, ...), or `null` for an entry not built from a rack
  /// module. Pure Dart-side passthrough, kept by the repository.
  final String? variant;

  /// The rack path this entry runs on ([FxRackPath]): derived by the
  /// repository from the entry's rack variant, and carried here so the
  /// performance render routes the rack as the live chain did.
  final FxRackPath rackPath;

  /// The factory preset's own values for this entry's module, by the
  /// preset's parameter names. Kept whatever this build could do with them,
  /// so a later build can rebuild the module from what the player loaded.
  final Map<String, double> source;

  @override
  int get typeCode => type.code;

  @override
  Map<String, dynamic> toJson() => {
    'type': type.code,
    // Only the cells the type uses: the rest are 0 by construction, and
    // fromJson restores them.
    'params': params.sublist(0, type.params.length),
    if (type._choices != null) 'choices': type._choices,
    // The keys below are omitted at their defaults, keeping the wire short.
    if (!enabled) 'enabled': false,
    if (slotId != null) 'slotId': slotId,
    if (placement != FxPlacement.post) 'placement': placement.wireName,
    if (!channels.isDefault) 'channels': channels.toJson(),
    if (rack != null) 'rack': rack!.toJson(),
    if (module != null) 'module': module,
    if (presetId != null) 'presetId': presetId,
    if (variant != null) 'variant': variant,
    if (rackPath != FxRackPath.none) 'rackPath': rackPath.name,
    if (source.isNotEmpty) 'source': source,
  };

  @override
  bool operator ==(Object other) =>
      other is BuiltInEffect &&
      other.type == type &&
      other.enabled == enabled &&
      other.slotId == slotId &&
      other.placement == placement &&
      other.channels == channels &&
      other.rack == rack &&
      other.module == module &&
      other.presetId == presetId &&
      other.variant == variant &&
      other.rackPath == rackPath &&
      _listEquals(other.params, params) &&
      _sourceEquals(other.source, source);

  @override
  int get hashCode => Object.hash(
    type,
    enabled,
    slotId,
    placement,
    channels,
    rack,
    module,
    presetId,
    variant,
    rackPath,
    Object.hashAll(params),
    Object.hashAllUnordered([
      for (final e in source.entries) Object.hash(e.key, e.value),
    ]),
  );

  static bool _sourceEquals(Map<String, double> a, Map<String, double> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  static bool _listEquals(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// A hosted VST3/CLAP plugin in a chain entry, identified by its [ref].
///
/// Carries the plugin identity, the user-tweaked [paramValues] (persisted), the
/// opaque [state] blob (persisted, base64), and the live [params] metadata
/// enumerated from the loaded plugin (transient). An unresolved plugin (its
/// `ref` no longer matches an installed plugin) is still a [PluginEffect] —
/// never silently dropped — so its identity + state survive a reload (D-MISS).
@immutable
final class PluginEffect extends TrackEffect {
  /// Creates a [PluginEffect] for [ref], optionally seeded with persisted
  /// [paramValues] / [state] and live [params] metadata.
  const new({
    required this.ref,
    this.paramValues = const {},
    this.params = const [],
    this.state = '',
    this.name = '',
    this.enabled = true,
    this.slotId,
    this.placement = FxPlacement.post,
    this.channels = FxChannels.defaults,
    this.rack,
    this.module,
  });

  /// Rebuilds a [PluginEffect] from a persisted `{type, plugin, paramValues,
  /// state}` entry. Absent / malformed fields decode to empty (a part-4
  /// `{type, plugin}` entry stays readable). A missing `enabled` decodes
  /// `true` (R15); a missing `slotId` stays null for the repository write
  /// boundary to mint (A9).
  factory fromJson(Map<String, dynamic> json) {
    final raw = json['paramValues'];
    final values = <int, double>{};
    if (raw is Map) {
      raw.forEach((key, value) {
        final id = int.tryParse(key.toString());
        if (id != null && value is num) values[id] = value.toDouble();
      });
    }
    // Same wrong-typed-field tolerance as BuiltInEffect.fromJson.
    final rawEnabled = json['enabled'];
    final rawSlotId = json['slotId'];
    if (json.containsKey('placement') && json['placement'] == null) {
      throw const FormatException('invalid effect placement');
    }
    if (json.containsKey('channels') &&
        json['channels'] is! Map<String, dynamic>) {
      throw const FormatException('invalid effect channels');
    }
    return PluginEffect(
      ref: PluginRef.fromJson(json['plugin'] as Map<String, dynamic>),
      paramValues: values,
      state: (json['state'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      enabled: rawEnabled is! bool || rawEnabled,
      slotId: rawSlotId is String ? rawSlotId : null,
      placement: FxPlacement.fromWireName(json['placement']),
      channels: json['channels'] is Map<String, dynamic>
          ? FxChannels.fromJson(json['channels'] as Map<String, dynamic>)
          : FxChannels.defaults,
      rack: FxRack.fromJson(json['rack']),
      module: json['module'] is String ? json['module'] as String : null,
    );
  }

  /// The hosted plugin's identity.
  final PluginRef ref;

  /// Persisted plain parameter values keyed by parameter id. Only params the
  /// user has changed are stored; an absent id falls back to the plugin's
  /// default. Empty when no param has been tweaked.
  final Map<int, double> paramValues;

  /// The plugin's opaque state, base64-encoded (umbrella D-P1). Persisted as-is
  /// (it is the wire form); the repository base64-decodes it to bytes only when
  /// restoring the plugin. Empty when the plugin has no state.
  final String state;

  /// Live parameter metadata enumerated from the loaded plugin, in plugin
  /// order. Transient — populated at load time, never persisted (a reload
  /// re-enumerates it), so it is excluded from equality and [toJson].
  final List<PluginParamInfo> params;

  /// The plugin's user-visible display name, persisted so it survives a restart
  /// even before the catalog rescans — and so a missing plugin's placeholder
  /// reads as its name rather than a cryptic id. Re-resolved from the catalog
  /// (which wins) once a scan completes. Empty when never resolved.
  final String name;

  /// Whether this entry is audible (R16) — see [BuiltInEffect.enabled]. A
  /// disabled plugin keeps its own DSP state (its tail resumes on re-enable).
  final bool enabled;

  /// The entry's stable per-slot identity (A9) — see [BuiltInEffect.slotId].
  final String? slotId;

  @override
  final FxPlacement placement;

  @override
  final FxChannels channels;

  @override
  final FxRack? rack;

  @override
  final String? module;

  @override
  int get typeCode => kPluginFxCode;

  @override
  Map<String, dynamic> toJson() => {
    'type': kPluginFxCode,
    'plugin': ref.toJson(),
    if (paramValues.isNotEmpty)
      'paramValues': {for (final e in paramValues.entries) '${e.key}': e.value},
    if (state.isNotEmpty) 'state': state,
    if (name.isNotEmpty) 'name': name,
    // Omitted when default so a pre-FX-v3 chain's encoding is byte-unchanged.
    if (!enabled) 'enabled': false,
    if (slotId != null) 'slotId': slotId,
    if (placement != FxPlacement.post) 'placement': placement.wireName,
    if (!channels.isDefault) 'channels': channels.toJson(),
    if (rack != null) 'rack': rack!.toJson(),
    if (module != null) 'module': module,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginEffect &&
      other.ref == ref &&
      other.state == state &&
      other.name == name &&
      other.enabled == enabled &&
      other.slotId == slotId &&
      other.placement == placement &&
      other.channels == channels &&
      other.rack == rack &&
      other.module == module &&
      _mapEquals(other.paramValues, paramValues);

  @override
  int get hashCode => Object.hash(
    ref,
    state,
    name,
    enabled,
    slotId,
    placement,
    channels,
    rack,
    module,
    Object.hashAllUnordered([
      for (final e in paramValues.entries) Object.hash(e.key, e.value),
    ]),
  );

  static bool _mapEquals(Map<int, double> a, Map<int, double> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}

/// Encodes an ordered effects chain to a JSON string for persistence.
String encodeTrackEffects(List<TrackEffect> effects) =>
    jsonEncode([for (final e in effects) e.toJson()]);

/// Decodes a chain produced by [encodeTrackEffects]. Malformed JSON yields an
/// empty chain; invalid explicit effect metadata rejects the chain.
List<TrackEffect> decodeTrackEffects(String? encoded) {
  if (encoded == null || encoded.isEmpty) return const [];
  final Object? raw;
  try {
    raw = jsonDecode(encoded);
  } on FormatException {
    return const [];
  }
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is Map<String, dynamic>) TrackEffect.fromJson(item),
  ];
}
