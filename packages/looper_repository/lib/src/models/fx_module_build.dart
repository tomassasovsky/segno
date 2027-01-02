import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/src/models/fx_preset_additions.dart';
import 'package:looper_repository/src/models/fx_slot_ids.dart';
import 'package:looper_repository/src/models/track_effect.dart';

/// Which of the Dub Rack's two parallel paths a module runs on (#1430).
///
/// The rack's path entries form a parallel section: both paths start from
/// what the section is handed, each runs its own modules in chain order, and
/// the Amb-Verb's Amb-Dub Mix m sums them, the [amb] path at A(m) (1 up to
/// 50 %, then 1 - (2m - 1)^2) and the [dub] path at D(m) (min(1, (2m)^2)).
/// Each path carries its own dry, so with every path module off the rack
/// still passes A(m) + D(m) of its input: 1.64 at the default 40 %.
enum FxModulePath {
  /// The Doubler, the Dub Delay and the Dub-Verb.
  dub,

  /// The Amb-Verb.
  amb,
}

/// The rack path each entry of [chain] runs on, by index: a built-in entry's
/// rack variant's ([fxEntryBuild], [FxModuleBuild.path]) when its rack also
/// holds an Amb-Verb (a module on the [FxModulePath.amb] path), `null` for
/// any other. Derived, never stored, so it always agrees with the variant
/// the entry's controls come from.
///
/// So the paths exist only in a rack that has the Amb-Verb that mixes them.
/// A Dub path module anywhere else runs in series, as the module itself is:
/// the Dub delay passes its echoes only.
List<FxModulePath?> fxEntryPaths(List<TrackEffect> chain) {
  final own = [
    for (final fx in chain)
      if (fx is BuiltInEffect && fx.rack != null)
        fxEntryBuild(fx)?.path
      else
        null,
  ];
  final mixed = {
    for (var i = 0; i < chain.length; i++)
      if (own[i] == FxModulePath.amb) chain[i].rack!.id,
  };
  return [
    for (var i = 0; i < chain.length; i++)
      if (mixed.contains(chain[i].rack?.id)) own[i] else null,
  ];
}

/// What building one catalogue module on this engine amounts to: the effect
/// type, and which preset key feeds each of its parameters.
class FxModuleBuild {
  /// Creates an [FxModuleBuild].
  const new({
    required this.type,
    this.params = const [],
    this.unheard = const [],
    this.fixed = const {},
    this.labels = const {},
    this.shown = const {},
    this.sets = const {},
    this.path,
  });

  /// The engine effect this module becomes.
  final TrackEffectType type;

  /// The preset key feeding each engine parameter, in parameter order. A null
  /// entry is a parameter the preset says nothing about, which keeps the
  /// engine's own default.
  final List<String?> params;

  /// The preset's keys for controls that change no sound, on the Looper X or
  /// here. No surface shows them; a preset's values stay with the entry.
  final List<String> unheard;

  /// The value, in the parameter's own unit, of each engine parameter this
  /// variant does not expose but fixes (a four-band EQ's band frequencies in
  /// the racks that show only the gains), by parameter index.
  final Map<int, double> fixed;

  /// The parameter key a variant shows instead of the kind's own, by index
  /// (a parametric EQ's single band is "Mid", not "Lo mid").
  final Map<int, String> labels;

  /// The parameter as the rack shows it, by index, where its range is
  /// narrower than the kind's (the Drum Rack's ER rooms, 15 of the Reverb's
  /// 19 rooms). It is also the rack's own scale: a preset value is read on it
  /// (its [FxParamInfo.defaultValue] when the preset lacks the key). Its
  /// control works in this parameter's settings and writes the kind's setting
  /// for the same value ([fxEntryParam], [fxEntryShownSetting],
  /// [fxEntryKindSetting]).
  final Map<int, FxParamInfo> shown;

  /// The parameter a control also sets, by the control's own: turning the Dub
  /// Rack's Mid Freq puts the Mid Gain at the same position
  /// ([fxEntryWrites]).
  final Map<int, int> sets;

  /// The rack path this variant runs on, or `null` for none: in series, as
  /// every module outside the Dub Rack's paths.
  final FxModulePath? path;

  /// The engine parameters this variant shows, in order: those a preset key
  /// feeds, one that [sets] another right after it.
  /// A note's ([fxNoteTimes]) choice and time follow it: they are Segno's
  /// own, so no preset key feeds them.
  List<int> get exposed => [
    for (var i = 0; i < params.length; i++)
      if (params[i] != null && !sets.containsKey(i)) ...[
        ..._withTime(type, i),
        for (final e in sets.entries)
          if (e.value == i) e.key,
      ],
  ];
}

/// The rack variants of the Looper X modules, by module and family: each an
/// engine kind (one per module, except the Pitch shift, whose racks differ,
/// and the Distortion, whose Lo-Fi variant is the Overdrive, #1737, and
/// Studio variant the Amp, #1743), each variant exposing the controls its
/// racks show
/// (docs/plan/2026-10-20-looperx-derived-tables.md) and fixing the rest:
/// - the EQ: the Looper X's own controls, each rack fixing the bands it
///   does not show where the Looper X's rack sets them;
/// - the compressor: at the values each Looper X rack sets;
/// - the doubler: where a rack hides its separation, 49 %, the 50 ms the
///   Studio, Vocal and Vocal Tuner racks fix (the separation sets the
///   longest delay at 100 v + 1 ms, SEG-130);
/// - the Studio Rack's Dist: the Amp's STUDIO voicing on the D.I., as the
///   Looper X's Studio Rack runs its amp (SEG-120).
///
/// The first variant of each module is its default, the one "Add an effect"
/// uses (#887: Ed's 4-band, the Lo-Fi Rack's Para, whose Mid Freq moves the
/// bell, Ed's compressor, the Dub Rack's doubler, the Lo-Fi Rack's Distort).
const Map<String, Map<String, FxModuleBuild>> kFxModuleVariants = {
  'Four-band EQ': {
    "Ed's Rack": _edsEq,
    'Drum Rack': _drumEq,
    'Studio Rack': _vocalEq,
    'Vocal Rack': _vocalEq,
    'Vocal Tuner Rack': _vocalEq,
  },
  'Parametric EQ': {
    'Lo-Fi Rack': _paraEq,
    'Dub Rack': _dubEq,
    'Rhythmic Rack': _rhythmicEq,
  },
  'Compressor': {
    "Ed's Rack": _edsComp,
    'Drum Rack': _drumComp,
    'Dub Rack': _dubComp,
    'Studio Rack': _vocalComp,
    'Vocal Rack': _vocalComp,
    'Vocal Tuner Rack': _vocalComp,
  },
  'Transient': {'Drum Rack': _transient},
  'High-pass gate': {
    'Vocal Rack': _hpGate,
    'Vocal Tuner Rack': _hpGate,
    'Guitar Rack': _guitarGate,
  },
  'Doubler': {
    'Dub Rack': _dubDoubler,
    'Studio Rack': _doubler,
    'Vocal Rack': _doubler,
    'Vocal Tuner Rack': _doubler,
  },
  'Chorus': {"Ed's Rack": _chorus},
  'Wah': {"Ed's Rack": _wah, 'Guitar Rack': _wah},
  'Overdrive': {"Ed's Rack": _overdrive, 'Guitar Rack': _overdrive},
  'Distortion': {'Lo-Fi Rack': _loFiDistortion, 'Studio Rack': _studioDist},
  'Vinyl': {'Lo-Fi Rack': _vinyl},
  'Degrade': {'Lo-Fi Rack': _degrade},
  'Low-pass filter': {'Rhythmic Rack': _rhythmicLpf, 'Lo-Fi Rack': _lpf},
  'Spring reverb': {'Guitar Rack': _spring},
  'Dub delay': {'Dub Rack': _dubDelay},
  'Dub reverb': {'Dub Rack': _dubVerb},
  'Ambience': {'Dub Rack': _ambVerb},
  'Whammy': {'Guitar Rack': _whammy},
  'Pumper': {'Rhythmic Rack': _pumper},
  'Slicer': {'Rhythmic Rack': _slicer},
  'Octaver': {"Ed's Rack": _dualOctaver},
  'Amp': {"Ed's Rack": _ampCab, 'Guitar Rack': _ampCab},
  'Modulation': {'Guitar Rack': _guitarMod, 'Studio Rack': _studioMod},
  'Delay': {
    "Ed's Rack": _modeDelay,
    'Drum Rack': _drumDelay,
    'Guitar Rack': _modeDelay,
    'Lo-Fi Rack': _modeDelay,
    'Rhythmic Rack': _modeDelay,
    'Studio Rack': _modeDelay,
    'Vocal Rack': _modeDelay,
    'Vocal Tuner Rack': _modeDelay,
  },
  'Pitch shift': {'Studio Rack': _studioPitch, 'Vocal Rack': _vocalPitch},
  'Smart tune': {'Vocal Tuner Rack': _smartTune},
  'Harmonizer': {'Vocal Tuner Rack': _harmonizer},
  'Volume': {
    "Ed's Rack": _volume,
    'Drum Rack': _volume,
    'Dub Rack': _volume,
    'Guitar Rack': _volume,
    'Lo-Fi Rack': _volume,
    'Rhythmic Rack': _volume,
    'Studio Rack': _volume,
    'Vocal Rack': _volume,
    'Vocal Tuner Rack': _volume,
  },
  // Vocal and Ed's reverbs carry the same keys: an entry saved outside its
  // rack before entries stored their variant takes neither
  // (fxLegacyEntryVariant).
  'Reverb': {
    'Vocal Rack': _modeVerbBright,
    "Ed's Rack": _edsVerb,
    'Vocal Tuner Rack': _modeVerbBright,
    'Studio Rack': _modeVerb,
    'Rhythmic Rack': _modeVerb,
    'Drum Rack': _drumVerb,
  },
};

// The Room reverb's modes as the racks show them: HALL, STADIUM, ROOM and
// BOX, the kind's first four rooms. A preset stores one of four positions.
const FxParamInfo _verbMode = FxParamInfo(
  key: 'room_mode',
  unit: FxParamUnit.choice,
  steps: 4,
  atMin: 0,
  atMax: 3 / 18,
  defaultValue: 0,
);

// Vocal and Vocal Tuner racks: Length, Mix, the mode and Bright.
const FxModuleBuild _modeVerbBright = FxModuleBuild(
  type: TrackEffectType.roomVerb,
  params: ['Rev Length', 'Rev Mix', 'Rev Mode', 'Rev Bright'],
  shown: {2: _verbMode},
  labels: {2: 'room_mode'},
);

// Studio and Rhythmic racks: Length, Mix and the mode, with Bright at the
// 75 % their captures read (#891 s6rev 48-53, s14: the two racks' HALL is
// the same to the sample).
const FxModuleBuild _modeVerb = FxModuleBuild(
  type: TrackEffectType.roomVerb,
  params: ['Rev Length', 'Rev Mix', 'Rev Mode'],
  fixed: {3: 75},
  shown: {2: _verbMode},
  labels: {2: 'room_mode'},
);

// Ed's Rack: Length, Mix and Bright, on HALL. Its Rev Mode does not reach
// the sound on the Looper X (#1476: the four modes, chosen live or loaded
// from a preset, play HALL to -139 dB), so no control shows it.
const FxModuleBuild _edsVerb = FxModuleBuild(
  type: TrackEffectType.roomVerb,
  params: ['Rev Length', 'Rev Mix', null, 'Rev Bright'],
  unheard: ['Rev Mode'],
  fixed: {2: 0},
);

// Drum Rack: Length, Mix, the ER room, Lo/Hi, Tail/ER and Density. The
// rack's 15 rooms are the kind's rooms 4 to 18.
const FxModuleBuild _drumVerb = FxModuleBuild(
  type: TrackEffectType.roomVerb,
  params: [
    'Rev Length',
    'Rev Mix',
    'Rev ER',
    null,
    'Rev Lo/Hi',
    'Rev Tail/ER',
    'Rev Density',
  ],
  shown: {
    2: FxParamInfo(
      key: 'er_room',
      unit: FxParamUnit.choice,
      steps: 15,
      atMin: 4 / 18,
      atMax: 1,
      defaultValue: 7 / 14,
    ),
  },
  labels: {2: 'er_room'},
);

// Studio Rack: the whole Pitch Shift, the shift and the mix.
const FxModuleBuild _studioPitch = FxModuleBuild(
  type: TrackEffectType.studioPitch,
  params: ['Pitch Shift', 'Pitch Mix'],
);

// Vocal Rack: the same controls on a shifter of its own.
const FxModuleBuild _vocalPitch = FxModuleBuild(
  type: TrackEffectType.vocalPitch,
  params: ['Pitch Shift', 'Pitch Mix'],
);

// Dub Rack: the whole Dub delay, on the Mode delay's Dub position (#1473),
// on the Dub path. It passes echoes only (#891), so its mix is held at
// 100 %: the path's dry is the rack's paths' to give.
const FxModuleBuild _dubDelay = FxModuleBuild(
  type: TrackEffectType.modeDelay,
  params: [
    'Del Time',
    'Del Feedback',
    null,
    null,
    null,
    'Del Damp',
    'Del L/R Ratio',
    'Del Reso',
    'Del Res-Freq',
  ],
  fixed: {2: 100, 3: _dubDelayMode},
  path: FxModulePath.dub,
);

// Ed's and Guitar racks: the whole Amp, its four controls and the cabinet.
const FxModuleBuild _ampCab = FxModuleBuild(
  type: TrackEffectType.ampCab,
  params: ['Amp Drive', 'Amp Bass', 'Amp Treble', 'Amp Modern', 'Cab'],
);

// Guitar Rack: the whole Mod, its rate, depth, mix and mode. The rack's
// modes are the kind's first three (CHORUS, PHASER, FLANGER), so its control
// shows those and a preset's 0, 0.5 and 1 land on them.
const FxModuleBuild _guitarMod = FxModuleBuild(
  type: TrackEffectType.mod,
  params: ['Mod Rate', 'Mod Depth', 'Mod Mix', 'Mod Mode'],
  shown: {
    3: FxParamInfo(
      key: 'mod_mode',
      unit: FxParamUnit.choice,
      steps: 3,
      atMin: 0,
      atMax: 2 / 3,
      defaultValue: 0,
    ),
  },
);

// Studio Rack: rate, depth and mode, Chorus or Tremolo (the kind's first
// and last). It shows no mix: its chorus is the Guitar Rack's at 50 %
// (#891, the voice at the same share of the dry). Its Doubler Mix belongs
// to the Doubler module.
const FxModuleBuild _studioMod = FxModuleBuild(
  type: TrackEffectType.mod,
  params: ['Mod Rate', 'Mod Depth', null, 'Mod Mode'],
  fixed: {2: 50},
  shown: {
    3: FxParamInfo(
      key: 'studio_mod_mode',
      unit: FxParamUnit.choice,
      steps: 2,
      atMin: 0,
      atMax: 1,
      defaultValue: 0,
    ),
  },
);

// Ed's Rack: the whole Dual Octaver, high mode, both octaves' levels and
// the mix.
const FxModuleBuild _dualOctaver = FxModuleBuild(
  type: TrackEffectType.dualOctaver,
  params: ['Oct High Mode', 'Octave 1 Vol', 'Octave Mix', 'Octave 2 Vol'],
);

// The kind's Drum and Dub positions, its last two of fourteen.
const double _drumDelayMode = 12 / 13;
const double _dubDelayMode = 1;

// The seven racks with the Looper X's mode delay: time (a note value),
// feedback, mix and mode. Their mode shows the kind's first twelve, the
// Looper X's twelve.
const FxModuleBuild _modeDelay = FxModuleBuild(
  type: TrackEffectType.modeDelay,
  params: ['Del Time', 'Del Feedback', 'Del Mix', 'Del Mode'],
  shown: {
    3: FxParamInfo(
      key: 'delay_mode',
      unit: FxParamUnit.choice,
      steps: 12,
      atMin: 0,
      atMax: 11 / 13,
      defaultValue: 0,
    ),
  },
);

// Drum Rack: time, feedback, mix and Freq, on the Drum's own delay (#1473).
const FxModuleBuild _drumDelay = FxModuleBuild(
  type: TrackEffectType.modeDelay,
  params: ['Del Time', 'Del Feedback', 'Del Mix', null, 'Del Freq'],
  fixed: {3: _drumDelayMode},
);

// Dub Rack: the whole Dub-Verb, decay and volume, on the Dub path.
const FxModuleBuild _dubVerb = FxModuleBuild(
  type: TrackEffectType.dubVerb,
  params: ['Dub-Verb Dec', 'Dub-Verb Vol'],
  path: FxModulePath.dub,
);

// Dub Rack: the Amb-Verb's decay and volume (the source spells its volume key
// in lower case) and the rack's Amb-Dub Mix, which the source groups with
// it and which mixes the rack's two paths. On the Amb path.
const FxModuleBuild _ambVerb = FxModuleBuild(
  type: TrackEffectType.ambVerb,
  params: ['Amb-Verb Dec', 'Amb-verb Vol', 'Amb-Dub Mix'],
  path: FxModulePath.amb,
);

// Rhythmic Rack: the whole Pumper, rate (a note value) and depth.
const FxModuleBuild _pumper = FxModuleBuild(
  type: TrackEffectType.pumper,
  params: ['Pumper Rate', 'Pumper Depth'],
);

// Rhythmic Rack: the whole Slicer, pattern, step (a note value) and mix.
const FxModuleBuild _slicer = FxModuleBuild(
  type: TrackEffectType.slicer,
  params: ['Slic Patt', 'Slic Step Len', 'Slic Mix'],
);

// Vocal Tuner Rack: the whole Smart Tune. Tracking sets how sure the detector
// has to be of a note, and Audio Type the range of notes it looks in, with
// the latency that takes.
const FxModuleBuild _smartTune = FxModuleBuild(
  type: TrackEffectType.smartTune,
  params: [
    'Speed',
    'Scale Root',
    'Scale Type',
    'Reference',
    'Tracking',
    'Audio Type',
  ],
);

// Vocal Tuner Rack: the Harmonizer (SEG-85). A voice's stored pitch is a
// position in the list of the mode it was saved in, so it feeds both the
// Scale interval and the Auto one, and the mode picks which plays. Tightness
// changes nothing in the sound on the Looper X, so no control shows it.
const FxModuleBuild _harmonizer = FxModuleBuild(
  type: TrackEffectType.harmonizer,
  params: [
    'Mode',
    'Key',
    'Scale',
    'Stereo',
    'Lead Vol',
    'Harm Vol',
    'Low EQ',
    'Low EQ Freq',
    'Mid EQ',
    'Mid EQ Freq',
    'High EQ',
    'High EQ Freq',
    'Voice 1',
    'Voice 1 Pitch',
    'Voice 1 Pitch',
    'Voice 1 Vol',
    'Voice 1 Gender',
    'Voice 1 Pan',
    'Voice 1 Delay',
    'Voice 2',
    'Voice 2 Pitch',
    'Voice 2 Pitch',
    'Voice 2 Vol',
    'Voice 2 Gender',
    'Voice 2 Pan',
    'Voice 2 Delay',
    'Auto Source',
  ],
  unheard: ['Tightness'],
);

// Guitar Rack: the whole Whammy, pedal and range.
const FxModuleBuild _whammy = FxModuleBuild(
  type: TrackEffectType.whammy,
  params: ['Whammy Pedal', 'Whammy Range'],
);

// Guitar Rack: the whole spring.
const FxModuleBuild _spring = FxModuleBuild(
  type: TrackEffectType.spring,
  params: ['Spring Time', 'Spring Mix'],
);

// Lo-Fi Rack: the whole vinyl.
const FxModuleBuild _vinyl = FxModuleBuild(
  type: TrackEffectType.vinyl,
  params: ['Vinyl Drive', 'Vinyl Freq', 'Vinyl Noise', 'Vinyl Noise-Tone'],
);

// Lo-Fi Rack: the whole degrade.
const FxModuleBuild _degrade = FxModuleBuild(
  type: TrackEffectType.degrade,
  params: ['Degrade Freq', 'Degrade Filter', 'Degrade Mix'],
);

// Lo-Fi Rack: cutoff and resonance.
const FxModuleBuild _lpf = FxModuleBuild(
  type: TrackEffectType.lpf,
  params: ['LPF Cutoff', 'LPF Reso'],
);

// Rhythmic Rack: cutoff and resonance, and the LFO over the cutoff (depth,
// and rate, a note value).
const FxModuleBuild _rhythmicLpf = FxModuleBuild(
  type: TrackEffectType.lpf,
  params: ['LPF Cutoff', 'LPF Reso', 'LPF LFO Depth', 'LPF LFO Rate'],
);

// Lo-Fi Rack: drive and tone, on the Overdrive. The Looper X's Lo-Fi Distort
// is its overdrive, the Guitar Rack's OvDrive times 1.6 to a residual of
// -73 dB (#1737, session s19lofi), so the level is fixed there.
const FxModuleBuild _loFiDistortion = FxModuleBuild(
  type: TrackEffectType.overdrive,
  params: ['Dist Drive', 'Dist Tone'],
  fixed: {2: _loFiDistortLevelDb},
);

/// The Lo-Fi Distort's gain over the OvDrive, 1.6, in dB.
const double _loFiDistortLevelDb = 4.082399653118496;

// Studio Rack: the drive, on the Amp's STUDIO voicing with the D.I. The
// Looper X's Studio Dist is its amp simulator through the Studio Rack's
// mapping (SEG-120): Dist Drive into the amp's Drive and Soft Clip, Bass and
// Treble at 50 %, no cabinet. Modern is not read there.
const FxModuleBuild _studioDist = FxModuleBuild(
  type: TrackEffectType.ampCab,
  params: ['Dist Drive'],
  // Bass and Treble 50 %, Modern 50 % (unread), the D.I., STUDIO.
  fixed: {1: 50, 2: 50, 3: 50, 4: 0, 5: 1},
);

// Ed's and Guitar racks: drive and tone.
const FxModuleBuild _overdrive = FxModuleBuild(
  type: TrackEffectType.overdrive,
  params: ['OD Drive', 'OD Tone'],
);

// Dub Rack: mix and separation, on the Dub path.
const FxModuleBuild _dubDoubler = FxModuleBuild(
  type: TrackEffectType.doubler,
  params: ['Doubler Mix', 'Doubler Sep'],
  path: FxModulePath.dub,
);

// Studio, Vocal and Vocal Tuner racks: the mix, the separation held at
// 49 %, the longest delay at 50 ms as these racks fix it (SEG-130).
const FxModuleBuild _doubler = FxModuleBuild(
  type: TrackEffectType.doubler,
  params: ['Doubler Mix'],
  fixed: {1: 49},
);

// Ed's Rack: the whole chorus.
const FxModuleBuild _chorus = FxModuleBuild(
  type: TrackEffectType.chorus,
  params: ['Chor Rate', 'Chor Depth', 'Chor Mix'],
);

// Ed's and Guitar racks: the pedal.
const FxModuleBuild _wah = FxModuleBuild(
  type: TrackEffectType.wah,
  params: ['Wah Pedal'],
);

// Ed's Rack: the whole compressor.
const FxModuleBuild _edsComp = FxModuleBuild(
  type: TrackEffectType.compressor,
  params: [
    'Comp Thresh',
    'Comp Ratio',
    'Comp Attack',
    'Comp Release',
    'Comp Make-Up',
  ],
);

// Drum Rack: threshold, attack and make-up; a hidden 4 : 1 ratio and 50 ms
// release, as the Looper X's Drum Rack sets them.
const FxModuleBuild _drumComp = FxModuleBuild(
  type: TrackEffectType.compressor,
  params: ['Comp Thresh', null, 'Comp Attack', null, 'Comp Make-Up'],
  fixed: {1: 4, 3: 50},
);

// Studio, Vocal and Vocal Tuner racks: threshold and make-up; a hidden
// 4 : 1 ratio, 4 ms attack and 80 ms release, as the Looper X's Vocal Rack
// sets them.
const FxModuleBuild _vocalComp = FxModuleBuild(
  type: TrackEffectType.compressor,
  params: ['Comp Thresh', null, null, null, 'Comp Make-Up'],
  fixed: {1: 4, 2: 4, 3: 80},
);

// Dub Rack: threshold and make-up; a hidden 6 : 1 ratio, 1 ms attack and
// 80 ms release (measured, #891).
const FxModuleBuild _dubComp = FxModuleBuild(
  type: TrackEffectType.compressor,
  params: ['Comp Thresh', null, null, null, 'Comp Make-Up'],
  fixed: {1: 6, 2: 1, 3: 80},
);

// Every rack: its own level, -12 to +12 dB on the Looper X's scale, which is
// the kind's.
const FxModuleBuild _volume = FxModuleBuild(
  type: TrackEffectType.volume,
  params: ['Master Vol'],
);

// Drum Rack: the whole transient shaper.
const FxModuleBuild _transient = FxModuleBuild(
  type: TrackEffectType.transient,
  params: ['Attack', 'Attack Length', 'Sustain'],
);

// Vocal and Vocal Tuner racks: the high-pass and the gate's threshold, the
// gate's release held at the Looper X's (7.4 ms to fall 20 dB, 3000^(1/4)
// on the 1..3000 ms taper, the value that stores exactly 0.25) and the
// detector off.
const FxModuleBuild _hpGate = FxModuleBuild(
  type: TrackEffectType.hpGate,
  params: ['Highpass', 'Gate Thresh'],
  fixed: {2: 7.400828044922851, 3: 0.5},
);

// Guitar Rack (segno's, #1644: the Looper X's has no gate): the same
// controls, timed for a guitar's decay. It closes on the input's RMS over
// 10 ms, so a steady floor reads as its level and not as its highest
// peaks, and a fading note closes it as it reaches the floor; a note's
// first crest opens it at once. After the Looper X's 250 ms hold it falls
// 20 dB every 276 ms, 60 dB in about 0.8 s, where the Vocal Rack's falls
// 20 dB in 7.4 ms.
const FxModuleBuild _guitarGate = FxModuleBuild(
  type: TrackEffectType.hpGate,
  params: ['Highpass', 'Gate Thresh'],
  fixed: {2: 276, 3: 10},
);

// The EQ layouts (the kind's "layout" choice).
const double _layoutShelves = 0;
const double _layoutCuts = 1;
const double _layoutBells = 2;

// Ed's Rack: every control of the generic EQ, four bells and both cuts.
const FxModuleBuild _edsEq = FxModuleBuild(
  type: TrackEffectType.eq,
  params: [
    'EQ Low Cut',
    'EQ Low',
    'EQ Low Freq',
    'EQ Low Q',
    'EQ Lo Mid',
    'EQ Lo Mid Freq',
    'EQ Lo Mid Q',
    'EQ Hi Mid',
    'EQ Hi Mid Freq',
    'EQ Hi Mid Q',
    'EQ High',
    'EQ High Freq',
    'EQ High Q',
    'EQ High Cut',
  ],
  fixed: {14: _layoutCuts},
);

// Drum Rack: a low shelf at 200 Hz (Q 0.5) and a high shelf at 4 kHz
// (Q 0.7), each applying 2/3 of the gain its control shows, a swept mid bell
// at Q 0.9, and no cuts. A shelf's Q row shows Q^2 / 0.4 (its 0.4..2 shown
// on the bells' 0.4..10), so Q 0.5 and 0.7 are fixed as 0.625 and 1.225.
const FxModuleBuild _drumEq = FxModuleBuild(
  type: TrackEffectType.eq,
  params: [
    null,
    'EQ Low',
    null,
    null,
    'EQ Mid',
    'EQ Mid Freq',
    null,
    null,
    null,
    null,
    'EQ High',
  ],
  fixed: {
    2: 200,
    3: 0.625,
    6: 0.9,
    7: 0,
    11: 4000,
    12: 1.225,
    14: _layoutShelves,
  },
  labels: {4: 'mid_gain', 5: 'mid_freq'},
);

// Studio, Vocal and Vocal Tuner racks: four gains, on bells at 300, 900,
// 2700 and 8100 Hz (Q 3.6, 1.2, 1.2 and 3.6), and no cuts.
const FxModuleBuild _vocalEq = FxModuleBuild(
  type: TrackEffectType.eq,
  params: [
    null,
    'EQ Low',
    null,
    null,
    'EQ Mid',
    null,
    null,
    'EQ High',
    null,
    null,
    'EQ Air',
  ],
  fixed: {
    2: 300,
    3: 3.6,
    5: 900,
    6: 1.2,
    8: 2700,
    9: 1.2,
    11: 8100,
    12: 3.6,
    14: _layoutBells,
  },
  labels: {4: 'mid_gain', 7: 'high_gain', 10: 'air_gain'},
);

// Dub Rack: low cut, one bell at 2 kHz, high cut. As on the Looper X, Mid
// Freq does not move the bell: it sets its gain, as Mid Gain does, and the
// last one moved wins (SEG-214). A preset loads Mid Gain's.
const FxModuleBuild _dubEq = FxModuleBuild(
  type: TrackEffectType.eq,
  params: [
    'EQ Low Cut',
    null,
    null,
    null,
    null,
    null,
    null,
    'EQ Mid Gain',
    null,
    'EQ Mid Q',
    null,
    null,
    null,
    'EQ High Cut',
    null,
    'EQ Mid Freq',
  ],
  fixed: {1: 0, 4: 0, 8: 2000, 10: 0, 14: _layoutCuts},
  labels: {7: 'mid_gain', 9: 'mid_q', 15: 'mid_freq'},
  sets: {15: 7},
);

// Lo-Fi Rack: low cut, one bell, high cut. The bell is the high-mid band, as
// on the Looper X (120..16000 Hz).
const FxModuleBuild _paraEq = FxModuleBuild(
  type: TrackEffectType.eq,
  params: [
    'EQ Low Cut',
    null,
    null,
    null,
    null,
    null,
    null,
    'EQ Mid Gain',
    'EQ Mid Freq',
    'EQ Mid Q',
    null,
    null,
    null,
    'EQ High Cut',
  ],
  fixed: {1: 0, 4: 0, 10: 0, 14: _layoutCuts},
  labels: {7: 'mid_gain', 8: 'mid_freq', 9: 'mid_q'},
);

// Rhythmic Rack: the parametric EQ with its Q hidden at 1.0 (measured).
const FxModuleBuild _rhythmicEq = FxModuleBuild(
  type: TrackEffectType.eq,
  params: [
    'EQ Low Cut',
    null,
    null,
    null,
    null,
    null,
    null,
    'EQ Mid Gain',
    'EQ Mid Freq',
    null,
    null,
    null,
    null,
    'EQ High Cut',
  ],
  fixed: {1: 0, 4: 0, 9: 1, 10: 0, 14: _layoutCuts},
  labels: {7: 'mid_gain', 8: 'mid_freq'},
);

/// Builds the chain entries for a whole factory rack out of [source] with
/// segno's additions to it ([fxWithAdditions]): one entry per module the
/// preset holds, in rack order (see [fxPresetModules]). A preset that changes
/// its level ends in a Volume pedal.
///
/// With [onlyEnabled], the modules the preset leaves off are left out.
List<BuiltInEffect> fxRackEntries(FxPreset source, {bool onlyEnabled = false}) {
  final preset = fxWithAdditions(source);
  final entries = [
    for (final module in fxPresetModules(preset)) fxModuleEntry(module, preset),
  ];
  if (onlyEnabled) entries.retainWhere((entry) => entry.enabled);
  return entries;
}

/// A factory rack built from [preset] the way the Effects library adds one:
/// the entries of [fxRackEntries] (only the modules the preset turns on with
/// [onlyEnabled]) at [placement], grouped under [into], or under a new
/// [FxRack] named after the preset with its family's art.
///
/// Slot ids are left as [fxRackEntries] gives them; the caller mints them.
List<BuiltInEffect> fxFactoryRack(
  FxPreset preset, {
  required FxPlacement placement,
  FxRack? into,
  bool onlyEnabled = false,
}) {
  final rack =
      into ??
      FxRack(
        id: SlotIds.mint(),
        name: preset.name,
        art: kFxFamilySlugs[preset.family],
      );
  return [
    for (final entry in fxRackEntries(preset, onlyEnabled: onlyEnabled))
      entry.copyWith(placement: placement, rack: rack),
  ];
}

/// The catalogue pedal called [module] on its own, switched on: at
/// [preset]'s settings, or as the pedal comes when there is none. `null` when
/// the catalogue has no such pedal.
BuiltInEffect? fxLoneModule(
  String module, {
  required FxPlacement placement,
  FxPreset? preset,
}) {
  final found = fxModuleNamed(module);
  if (found == null) return null;
  final source = preset == null
      ? const FxPreset(family: '', name: '', id: '', type: 0, params: {})
      : fxWithAdditions(preset);
  return fxModuleEntry(
    found,
    source,
  ).copyWith(enabled: true, placement: placement);
}

/// The pedals of [preset]'s rack that [chain] does not have, by name, in rack
/// order.
List<String> fxSpareModules(FxPreset preset, List<TrackEffect> chain) {
  final there = {for (final fx in chain) ?fx.module};
  return [
    for (final module in fxPresetModules(fxWithAdditions(preset)))
      if (!there.contains(module.name)) module.name,
  ];
}

/// Where in [chain] the pedal [module] of [preset]'s rack belongs: before the
/// first pedal that comes after it in the rack.
int fxSparePlace(FxPreset preset, List<TrackEffect> chain, String module) {
  final order = [
    for (final each in fxPresetModules(fxWithAdditions(preset))) each.name,
  ];
  final own = order.indexOf(module);
  final after = chain.indexWhere(
    (fx) => fx.module != null && order.indexOf(fx.module!) > own,
  );
  return after < 0 ? chain.length : after;
}

/// What this engine builds for [module]: [family]'s variant, or the module's
/// default variant without a family.
FxModuleBuild fxModuleBuild(FxModule module, {String? family}) =>
    kFxModuleVariants[module.name]![fxModuleVariant(module, family: family)]!;

/// The family whose variant [fxModuleBuild] gives for [module] and
/// [family]: [family] when the module has that variant, its default
/// variant's otherwise.
String fxModuleVariant(FxModule module, {String? family}) {
  final variants = kFxModuleVariants[module.name]!;
  return family != null && variants.containsKey(family)
      ? family
      : variants.keys.first;
}

/// The rack variant [entry] was built as, or `null` when it is not one: its
/// stored [BuiltInEffect.variant] of its [BuiltInEffect.module] in
/// [kFxModuleVariants], when that variant runs on the entry's own type.
///
/// What a surface shows for a rack pedal: [FxModuleBuild.exposed], under
/// [FxModuleBuild.labels]. Any other entry shows every parameter of its type
/// that is heard.
FxModuleBuild? fxEntryBuild(BuiltInEffect entry) {
  final name = entry.module;
  final variant = entry.variant;
  if (name == null || variant == null) return null;
  final build = kFxModuleVariants[name]?[variant];
  return build?.type == entry.type ? build : null;
}

/// Writes [build]'s fixed rows ([FxModuleBuild.fixed]) into [params], a
/// [type] entry's settings.
void _setFixedRows(
  FxModuleBuild build,
  TrackEffectType type,
  List<double> params,
) {
  for (final e in build.fixed.entries) {
    if (e.key < type.params.length && e.key < params.length) {
      params[e.key] = type.params[e.key].settingFor(e.value);
    }
  }
}

/// [entry] with its rack variant's fixed rows ([FxModuleBuild.fixed]) at the
/// values the variant holds them at, or [entry] itself when it has no
/// variant or already holds them. No control reaches a fixed row, so a
/// chain saved before a variant's fixed values or ranges changed would keep
/// sounding its old ones: decoding a chain (`decodeTrackEffects`) applies
/// them, as building the entry does ([fxModuleEntry]).
BuiltInEffect fxEntryWithFixedRows(BuiltInEffect entry) {
  final build = fxEntryBuild(entry);
  if (build == null || build.fixed.isEmpty) return entry;
  final params = List<double>.of(entry.params);
  _setFixedRows(build, entry.type, params);
  for (var i = 0; i < params.length; i++) {
    if (params[i] != entry.params[i]) return entry.copyWith(params: params);
  }
  return entry;
}

/// The variant an entry saved before entries stored theirs was built as, or
/// `null` when none fits: among the variants whose controls all appear in the
/// entry's [BuiltInEffect.source] (its [FxModuleBuild.unheard] ones among
/// them), the one of the family its rack was built from (its [FxRack.art]),
/// else the one with the most of them. Every factory preset of a family carries
/// all of its keys, so this is the family's own for a factory entry. When the
/// most is shared by variants built differently (the Dub and the Studio, Vocal
/// and Vocal Tuner compressors store the same keys and hold different fixed
/// rows), the keys cannot tell which it was, and the entry takes none: decoding
/// would otherwise write one variant's fixed rows over another's. Only the
/// conversion at decode (`decodeTrackEffects`) asks it.
String? fxLegacyEntryVariant(BuiltInEffect entry) {
  final name = entry.module;
  if (name == null) return null;
  final variants = kFxModuleVariants[name];
  if (variants == null) return null;
  String? found;
  var best = -1;
  var tied = false;
  for (final MapEntry(key: family, value: v) in variants.entries) {
    final keys = [...v.params.whereType<String>(), ...v.unheard];
    if (!keys.every(entry.source.containsKey)) continue;
    // The rack's own family wins outright: a Dub compressor that holds
    // `Comp Attack` fits the Drum variant too, with more keys.
    final art = entry.rack?.art;
    if (art != null && kFxFamilySlugs[family] == art) {
      found = family;
      tied = false;
      break;
    }
    if (keys.length > best) {
      best = keys.length;
      found = family;
      tied = false;
    } else if (keys.length == best && !identical(v, variants[found])) {
      tied = true;
    }
  }
  if (found == null || tied) return null;
  return variants[found]!.type == entry.type ? found : null;
}

/// The controls [entry] shows: the parameters, in order, and the key each is
/// named by. Its rack variant's ([fxEntryBuild]), or every parameter of its
/// type that is heard, under its own key. Every surface that lists or names
/// an entry's controls starts from these (the pedal, the two editors, the
/// control bindings), so a control has one name everywhere. The rack editor
/// lists a Harmonizer's in its own order and leaves out the ones its mode
/// does not read.
({List<int> params, List<String> keys}) fxEntryControls(BuiltInEffect entry) {
  final build = fxEntryBuild(entry);
  final own = {
    for (final t in fxNoteTimes(entry.type)) ...[t.choice, t.time],
  };
  final params =
      build?.exposed ??
      [
        for (final (i, p) in entry.type.params.indexed)
          if (p.heard && !own.contains(i)) ..._withTime(entry.type, i),
      ];
  return (
    params: params,
    keys: [
      for (final i in params) build?.labels[i] ?? entry.type.params[i].key,
    ],
  );
}

/// Every parameter a control of [entry] sets when its own, [param], goes to
/// [value], with the value each takes: [param], and the one its rack variant
/// ties to it ([FxModuleBuild.sets]).
Map<int, double> fxEntryWrites(BuiltInEffect entry, int param, double value) {
  final other = fxEntryBuild(entry)?.sets[param];
  return {param: value, ?other: value};
}

/// [entry] with each parameter in [values] at its value, and the ones its
/// rack variant ties to those that change ([fxEntryWrites]) with them. A tied
/// parameter [values] also names takes its own.
BuiltInEffect fxEntryWithSettings(
  BuiltInEffect entry,
  Map<int, double> values,
) {
  final params = List<double>.of(entry.params);
  for (final MapEntry(key: param, value: setting) in values.entries) {
    if (entry.params[param] == setting) continue;
    for (final write in fxEntryWrites(entry, param, setting).entries) {
      if (write.key == param || !values.containsKey(write.key)) {
        params[write.key] = write.value;
      }
    }
  }
  return entry.copyWith(params: params);
}

/// The settings [entry] has to change to be as it comes, with the value each
/// takes: every control it has ([fxEntryControls]), the ones its mode does
/// not read included, so the other mode is as it comes too. One that another of
/// them sets too ([fxEntryWrites]) is among them, to keep its own.
Map<int, double> fxEntryResets(BuiltInEffect entry) {
  final comes = {
    for (final param in fxEntryControls(entry).params)
      param: fxEntryKindSetting(
        entry,
        param,
        fxEntryParam(entry, param).defaultValue,
      ),
  };
  final written = {
    for (final MapEntry(key: param, :value) in comes.entries)
      if ((entry.params[param] - value).abs() >= 0.0005)
        ...fxEntryWrites(entry, param, value).keys,
  };
  return {
    for (final MapEntry(key: param, :value) in comes.entries)
      if (written.contains(param)) param: value,
  };
}

/// A time an effect takes as a note value ([note]) or, in its place, as a
/// time ([time]), and the parameter that chooses ([choice]: 0 the note, 1 the
/// time). The Looper X has only the notes; the other two are Segno's
/// (SEG-218).
class FxNoteTime {
  const new _({
    required this.note,
    required this.choice,
    required this.quarters,
    this.halves = false,
    this.wholeMs = false,
    this.bar = false,
  });

  /// The note value's parameter.
  final int note;

  /// The parameter that chooses between the note and the time.
  final int choice;

  /// The time's parameter, always the one after its [choice].
  int get time => choice + 1;

  /// Each note's length, in quarter notes, by its position.
  final List<double> quarters;

  /// Whether a note longer than [time] holds plays at half its length, and
  /// half again until it fits, rather than at the longest.
  final bool halves;

  /// Whether the effect plays a note's length cut to whole milliseconds.
  final bool wholeMs;

  /// Whether the first position is the signature's bar, whose length in
  /// [quarters] is 4/4's.
  final bool bar;

  /// Whether [entry] runs at its time.
  bool onTime(BuiltInEffect entry) => entry.params[choice] >= 0.5;

  /// The setting of [time] that lasts as long as [entry]'s note does at
  /// [bpm] in a signature over [tsDen], so a change to the time is not heard.
  /// With no tempo (0) the note runs at 120 BPM. [tsNum] is the signature's
  /// beats, for a note that is its bar.
  double settingOfNote(
    BuiltInEffect entry, {
    required double bpm,
    required int tsNum,
    required int tsDen,
  }) {
    final params = entry.type.params;
    final at = params[note].positionOf(entry.params[note]);
    // The tempo counts the signature's own beats.
    final quarterMs = 60000 / ((bpm > 0 ? bpm : 120) * 4 / tsDen);
    var length =
        (bar && at == 0 ? tsNum * 4 / tsDen : quarters[at]) * quarterMs;
    // A rate is how many of the note a second holds.
    if (params[time].unit == FxParamUnit.hz) length = 1000 / length;
    final longest = params[time].atMax;
    // A length a hair over plays at the longest: the effect cuts it to whole
    // frames first.
    while (halves && length > longest + .01) {
      length /= 2;
    }
    // A hair up first: a length that is whole can compute as just under it.
    if (wholeMs) length = (length + 1e-6).floorToDouble();
    return params[time]
        .settingFor(length.clamp(params[time].atMin, longest))
        .clamp(0.0, 1.0);
  }

  /// What to write, by parameter and in this order, for [entry] to run at its
  /// time, or at its note. The time is made as long as the note is first
  /// ([settingOfNote]), so the change is not heard.
  Map<int, double> settingsFor(
    BuiltInEffect entry, {
    required bool onTime,
    required double bpm,
    required int tsNum,
    required int tsDen,
  }) => {
    if (onTime)
      time: settingOfNote(entry, bpm: bpm, tsNum: tsNum, tsDen: tsDen),
    choice: onTime ? 1 : 0,
  };
}

/// The times an effect of [type] takes by note or by time.
List<FxNoteTime> fxNoteTimes(TrackEffectType type) =>
    _kFxNoteTimes[type] ?? const [];

const Map<TrackEffectType, List<FxNoteTime>> _kFxNoteTimes = {
  TrackEffectType.lpf: [
    FxNoteTime._(note: 3, choice: 4, quarters: _sweepQuarters),
  ],
  TrackEffectType.pumper: [
    FxNoteTime._(note: 0, choice: 2, quarters: _duckQuarters, bar: true),
  ],
  TrackEffectType.slicer: [
    FxNoteTime._(note: 1, choice: 3, quarters: _stepQuarters),
  ],
  TrackEffectType.modeDelay: [
    FxNoteTime._(note: 0, choice: 9, quarters: _delayQuarters, halves: true),
  ],
  TrackEffectType.harmonizer: [
    FxNoteTime._(
      note: 18,
      choice: 27,
      quarters: _voiceDelayQuarters,
      wholeMs: true,
    ),
    FxNoteTime._(
      note: 25,
      choice: 29,
      quarters: _voiceDelayQuarters,
      wholeMs: true,
    ),
  ],
};

// 8/4 to 1/16, the filter's sweeps.
const List<double> _sweepQuarters = [
  ...[8, 6, 5, 4, 3, 8 / 3, 2, 3 / 2, 4 / 3, 1, 3 / 4, 2 / 3, 1 / 2, 3 / 8],
  ...[1 / 3, 1 / 4],
];

// Bar, then 1/2 to 1/32T, the Pumper's ducks.
const List<double> _duckQuarters = [
  ...[4, 2, 4 / 3, 1, 2 / 3, 1 / 2, 1 / 3, 1 / 4, 1 / 6, 1 / 8, 1 / 12],
];

// 1/4 to 1/64, a letter of the Slicer's pattern. Its triplets are twice as
// long as their names, as the Looper X plays them.
const List<double> _stepQuarters = [
  ...[1, 4 / 3, 1 / 2, 2 / 3, 1 / 4, 1 / 3, 1 / 8, 1 / 6, 1 / 16],
];

// 1/32 to 8/4, the delay's list.
const List<double> _delayQuarters = [
  ...[1 / 8, 1 / 6, 3 / 16, 1 / 4, 1 / 3, 3 / 8, 1 / 2, 2 / 3, 3 / 4, 1],
  ...[4 / 3, 3 / 2, 2, 5 / 2, 3, 7 / 2, 4, 5, 6, 8],
];

// Off, then 1/128 to 4/4, a Harmonizer voice's list.
const List<double> _voiceDelayQuarters = [
  ...[0, 1 / 32, 1 / 24, 3 / 64, 1 / 16, 1 / 12, 3 / 32, 1 / 8, 1 / 6],
  ...[3 / 16, 1 / 4, 1 / 3, 3 / 8, 1 / 2, 2 / 3, 3 / 4, 1, 4 / 3, 3 / 2],
  ...[2, 5 / 2, 3, 4],
];

/// Parameter [param] of [type], and the choice and the time after it when it
/// is a note that can be a time instead.
List<int> _withTime(TrackEffectType type, int param) => [
  param,
  for (final t in fxNoteTimes(type))
    if (t.note == param) ...[t.choice, t.time],
];

/// Parameter [index] of [entry] as its surface shows it: its rack variant's
/// narrowed parameter ([FxModuleBuild.shown]), or its type's own.
FxParamInfo fxEntryParam(BuiltInEffect entry, int index) =>
    fxEntryBuild(entry)?.shown[index] ?? entry.type.params[index];

/// [entry]'s parameter [index] as a setting of [fxEntryParam]: the setting
/// that stands for the same value as the kind's.
double fxEntryShownSetting(BuiltInEffect entry, int index) =>
    fxEntryShownSettingFor(entry, index, entry.params[index]);

/// The setting of [fxEntryParam] that stands for the same value as
/// [kindSetting], a setting of [entry]'s parameter [index] (the entry's own
/// or another one, such as a value about to be written to it). A setting
/// outside the shown range clamps to its end.
double fxEntryShownSettingFor(
  BuiltInEffect entry,
  int index,
  double kindSetting,
) {
  final shown = fxEntryBuild(entry)?.shown[index];
  if (shown == null) return kindSetting;
  return shown.settingFor(entry.type.params[index].valueAt(kindSetting));
}

/// The kind's setting for parameter [index] of [entry] that stands for the
/// same value as [shownSetting], a setting of [fxEntryParam].
double fxEntryKindSetting(BuiltInEffect entry, int index, double shownSetting) {
  final shown = fxEntryBuild(entry)?.shown[index];
  if (shown == null) return shownSetting;
  return entry.type.params[index].settingFor(shown.valueAt(shownSetting));
}

/// Builds one chain entry for [module] out of [preset]'s values.
///
/// The entry's enabled bit follows the preset's own power key when it carries
/// one, and an added rack keeps it: the pedals arrive on or off as the preset
/// sets them, as the Looper X loads them.
BuiltInEffect fxModuleEntry(FxModule module, FxPreset preset) {
  final build = fxModuleBuild(module, family: preset.family);
  final type = build.type;
  assert(
    build.params.length <= type.params.length,
    '${module.name} maps more keys than ${type.name} reads',
  );
  final params = List<double>.of(type.defaultParams);
  for (var i = 0; i < build.params.length && i < type.params.length; i++) {
    final key = build.params[i];
    final shown = build.shown[i];
    final value = preset.params[key] ?? shown?.defaultValue;
    if (value == null) continue;
    params[i] = shown != null
        ? type.params[i].settingFor(shown.valueAt(value))
        : value.clamp(0.0, 1.0);
  }
  _setFixedRows(build, type, params);
  var enabled = true;
  for (final key in module.enables) {
    final value = preset.params[key];
    if (value != null) {
      enabled = value >= 0.5;
      break;
    }
  }
  return BuiltInEffect(
    type: type,
    params: params,
    enabled: enabled,
    // The catalogue's own name for the pedal.
    module: module.name,
    presetId: preset.id,
    // The rack variant it was built as, so every surface reads the same
    // controls whatever keys its source holds.
    variant: fxModuleVariant(module, family: preset.family),
    // Every value the preset gives this module — its power key, its own
    // parameters and the ones it shares with another module — so a later
    // build can rebuild the module from what was loaded.
    source: {
      for (final e in preset.params.entries)
        if (module.poweredBy(e.key) || module.owns(e.key)) e.key: e.value,
    },
  );
}
