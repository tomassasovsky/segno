import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';

/// Localized labels for the looper's effect types and effect parameters.
extension FxLabels on AppLocalizations {
  String effectTypeLabel(TrackEffectType type) => switch (type) {
    TrackEffectType.none => effectNone,
    TrackEffectType.drive => effectDrive,
    TrackEffectType.filter => effectFilter,
    TrackEffectType.delay => effectDelay,
    TrackEffectType.tremolo => effectTremolo,
    TrackEffectType.octaver => effectOctaver,
    TrackEffectType.echo => effectEcho,
    TrackEffectType.reverb => effectReverb,
    TrackEffectType.eq => effectEq,
    TrackEffectType.compressor => effectCompressor,
    TrackEffectType.transient => effectTransient,
    TrackEffectType.hpGate => effectHpGate,
    TrackEffectType.doubler => effectDoubler,
    TrackEffectType.chorus => effectChorus,
    TrackEffectType.wah => effectWah,
    TrackEffectType.overdrive => effectOverdrive,
    TrackEffectType.distortion => effectDistortion,
    TrackEffectType.vinyl => effectVinyl,
    TrackEffectType.degrade => effectDegrade,
    TrackEffectType.lpf => effectLpf,
    TrackEffectType.spring => effectSpring,
    TrackEffectType.dubVerb => effectDubVerb,
    TrackEffectType.ambVerb => effectAmbVerb,
    TrackEffectType.whammy => effectWhammy,
    TrackEffectType.pumper => effectPumper,
    TrackEffectType.slicer => effectSlicer,
    TrackEffectType.modeDelay => effectModeDelay,
    TrackEffectType.dualOctaver => effectDualOctaver,
    TrackEffectType.ampCab => effectAmpCab,
    TrackEffectType.mod => effectMod,
    TrackEffectType.roomVerb => effectRoomVerb,
    TrackEffectType.smartTune => effectSmartTune,
    TrackEffectType.studioPitch => effectStudioPitch,
    TrackEffectType.vocalPitch => effectVocalPitch,
    TrackEffectType.harmonizer => effectHarmonizer,
    TrackEffectType.volume => effectVolume,
  };

  /// The name of a built-in effect parameter, by its stable key. An unknown
  /// key reads as the key itself rather than as nothing.
  String fxParamName(FxParamInfo p) => fxParamKeyName(p.key);

  /// The value a built-in parameter's normalized [setting] stands for, with
  /// its unit, as one string: `35%`, `350 ms`, `12.5 ms`, `0.05 ms`,
  /// `440 Hz`, `1.2 kHz`, `15.5x`, `4.0:1`, a pitch interval, or a named
  /// position.
  ///
  /// Times and frequencies drop the decimal from 100 up, where a tenth is
  /// finer than a performer sets or hears; a time under 1 ms keeps two
  /// decimals; a frequency reads in kHz from 1000 Hz.
  String fxParamValueText(FxParamInfo p, double setting) {
    // The low-pass filter and the HP/Gate's high-pass are off at an end of
    // their range (the descriptor's off flag).
    if (p.isOffAt(setting)) {
      return fxValueOff;
    }
    final value = p.valueAt(setting);
    final tenths = (value * 10).round() / 10;
    // Smart Tune's reference reads to a tenth, as the Looper X shows it:
    // its whole range is 40 Hz, and A = 441 or 442 is what it is for.
    if (p.key == 'reference') return fxValueHzFine(tenths);
    // The Harmonizer's voices are late by whole milliseconds.
    if (p.key case 'voice_1_delay_ms' || 'voice_2_delay_ms') {
      return fxValueMs(value.round());
    }
    // A rate set by time goes down to a twentieth of a hertz.
    if (p.key case 'lfo_hz' || 'pumper_hz') {
      final hundredths = (value * 100).round() / 100;
      if (hundredths < 10) return fxValueHzFiner(hundredths);
    }
    return switch (p.unit) {
      FxParamUnit.percent => fxValuePercent(value.round()),
      FxParamUnit.ms =>
        tenths >= 100
            ? fxValueMs(value.round())
            : value > 0 && value < 0.995
            ? fxValueMsFiner((value * 100).round() / 100)
            : fxValueMsFine(tenths),
      FxParamUnit.hz =>
        value.round() >= 1000
            ? fxValueKhz(value / 1000)
            : tenths >= 100
            ? fxValueHz(value.round())
            : fxValueHzFine(tenths),
      FxParamUnit.semitones => _pitchInterval(value),
      FxParamUnit.times => fxValueTimes(value),
      FxParamUnit.choice => _choiceName(p, p.positionOf(setting)),
      FxParamUnit.db => fxValueDb(tenths),
      FxParamUnit.q => fxValueQ(value),
      FxParamUnit.seconds => fxValueSeconds(value),
      FxParamUnit.ratio =>
        tenths >= 100 ? fxValueRatioWhole(value.round()) : fxValueRatio(tenths),
    };
  }

  /// [decibels] as the Volume pedal prints it: with its sign, to a tenth.
  String fxPedalDbText(double decibels) {
    final tenths = (decibels * 10).round() / 10;
    return fxPedalDb(
      tenths > 0
          ? '+'
          : tenths < 0
          ? '-'
          : '',
      tenths.abs(),
    );
  }

  /// A pitch interval: unison, whole octaves or semitones, or semitones with
  /// one decimal for a setting between semitones (the octaver plays its shift
  /// as set; only its controls snap to semitones).
  String _pitchInterval(double semitones) {
    final whole = semitones.round();
    if ((semitones - whole).abs() >= 0.05) {
      final sign = semitones > 0 ? '+' : '-';
      return pitchSemitonesFine(sign, (semitones.abs() * 10).round() / 10);
    }
    if (whole == 0) return pitchUnison;
    final sign = whole > 0 ? '+' : '-';
    final magnitude = whole.abs();
    if (magnitude % 12 == 0) return pitchOctaves(sign, magnitude ~/ 12);
    return pitchSemitones(sign, magnitude);
  }

  /// The name of position [position] of choice parameter [p]: the octaver's
  /// mode or formants, the EQ's layout, the Whammy's range, the Pumper's
  /// rate, the Slicer's pattern or step, the LPF's LFO rate, the Mode
  /// delay's time or mode, the Dual Octaver's high mode, the Amp's cabinet
  /// or voicing, the Mod's mode, the Room reverb's room, Smart Tune's scale
  /// root or type, or one of the Harmonizer's choices. Any other reads as
  /// its 1-based number.
  String _choiceName(FxParamInfo p, int position) => switch ((
    p.key,
    position,
  )) {
    ('mode', 0) => octaverModePhaseVocoder,
    ('mode', 1) => octaverModePsola,
    ('formants', 0) => octaverFormantsHeld,
    ('formants', 1) => octaverFormantsMoved,
    ('whammy_range', 0) => pitchOctaves('-', 1),
    ('whammy_range', 1) => pitchOctaves('+', 1),
    ('pumper_rate', 0) => noteValueBar,
    ('pumper_rate', final i) => _pumperRates[i - 1],
    ('slicer_pattern', final i) => _slicerPatterns[i],
    ('slicer_step', final i) => _slicerSteps[i],
    ('lfo_rate', final i) => _lfoRates[i],
    ('delay_time', final i) => _delayTimes[i],
    (
      'delay_time_mode' ||
          'voice_1_delay_mode' ||
          'voice_2_delay_mode' ||
          'lfo_time_mode' ||
          'pumper_time_mode' ||
          'slicer_time_mode',
      final i,
    ) =>
      i == 0 ? fxTimeByNote : fxTimeByTime,
    ('delay_mode', final i) => _delayModes[i],
    ('cabinet', final i) => _cabinets[i],
    // The Looper X's rack modules, named as it names them, as the
    // cabinets are.
    ('voicing', 0) => 'Amp',
    ('voicing', _) => 'Studio Dist',
    ('mod_mode', final i) => _modModes[i],
    ('room' || 'room_mode', final i) => _rooms[i],
    ('er_room', final i) => _rooms[4 + i],
    ('scale_root', final i) => _notes[i],
    ('scale_type', final i) => _scaleTypes[i],
    ('tracking', final i) => _trackings[i],
    ('audio_type', final i) => _audioTypes[i],
    // The Harmonizer's choices, as the Looper X names them.
    ('harm_mode', 0) => 'Auto',
    ('harm_mode', _) => 'Scale',
    ('harm_source', 4) => 'MIDI',
    ('harm_source', final i) => routingInputOrdinal(i + 1),
    ('harm_key', final i) => _notes[(i + 9) % 12],
    ('harm_scale', final i) => _scaleTypes[i],
    ('harm_stereo' || 'voice_1' || 'voice_2', 0) => toggleOff,
    ('harm_stereo' || 'voice_1' || 'voice_2', _) => toggleOn,
    ('voice_1_interval' || 'voice_2_interval', final i) => _harmonyIntervals[i],
    ('voice_1_chord_interval' || 'voice_2_chord_interval', 3) => pitchUnison,
    ('voice_1_chord_interval' || 'voice_2_chord_interval', final i) =>
      _chordIntervals[i],
    ('voice_1_delay' || 'voice_2_delay', 0) => toggleOff,
    ('voice_1_delay' || 'voice_2_delay', final i) => _voiceDelays[i - 1],
    ('studio_mod_mode', 0) => 'Chorus',
    ('studio_mod_mode', _) => 'Tremolo',
    ('oct_high_mode', 0) => toggleOff,
    ('oct_high_mode', _) => toggleOn,
    ('layout', 0) => eqLayoutShelves,
    ('layout', 1) => eqLayoutBellsCuts,
    ('layout', 2) => eqLayoutBells,
    _ => '${position + 1}',
  };

  /// The Pumper's note values after Bar, in its rate's order.
  static const List<String> _pumperRates = [
    '1/2',
    '1/2T',
    '1/4',
    '1/4T',
    '1/8',
    '1/8T',
    '1/16',
    '1/16T',
    '1/32',
    '1/32T',
  ];

  /// The Slicer's patterns, as the Looper X writes them: a capital letter a
  /// step, a lower-case one half a step, `_` a rest, `<` the step before
  /// backwards.
  static const List<String> _slicerPatterns = [
    'AABB',
    'ABCC',
    'AACD',
    'ABC_',
    'A_C_',
    'A_CC',
    'A___C___',
    'ABcccc',
    'AAccdd',
    'AB__dd',
    'AA__dd',
    'ABC<',
    'AB_<',
    'AA_<',
    'A_B_C<',
    'AB<<',
    '<<<<',
    'AABB Fd1',
    'AABB Fd2',
    'AABB Fd3',
  ];

  /// The Slicer's step note values, in its step's order.
  static const List<String> _slicerSteps = [
    '1/4',
    '1/4T',
    '1/8',
    '1/8T',
    '1/16',
    '1/16T',
    '1/32',
    '1/32T',
    '1/64',
  ];

  /// The Mode delay's times, shortest first, in its time's order.
  static const List<String> _delayTimes = [
    '1/32',
    '1/16T',
    '1/32D',
    '1/16',
    '1/8T',
    '1/16D',
    '1/8',
    '1/4T',
    '1/8D',
    '1/4',
    '2/4T',
    '1/4D',
    '2/4',
    '5/8',
    '3/4',
    '7/8',
    '4/4',
    '5/4',
    '6/4',
    '8/4',
  ];

  /// The Amp's cabinets, as the Looper X names them.
  static const List<String> _cabinets = [
    'D.I.',
    'BRIT',
    '1x8"',
    '1x12"',
    '2x10"',
    '2x12"',
    '4x10"',
    '4x12"',
    '1x15"',
    'BASS',
    '4x10"',
    'RADIO',
  ];

  /// The notes from C, as the Looper X names Smart Tune's scale root.
  static const List<String> _notes = [
    'C',
    'C#',
    'D',
    'D#',
    'E',
    'F',
    'F#',
    'G',
    'G#',
    'A',
    'A#',
    'B',
  ];

  /// Smart Tune's scale types, as the Looper X names them.
  static const List<String> _scaleTypes = [
    'Major',
    'Minor',
    'Harm Min',
    'Melo Min',
    'Dorian',
    'Phrygian',
    'Lydian',
    'Mixo',
    'Locrian',
    'Chromatic',
    'Penta',
    'Maj Triad',
    'Min Triad',
    'Root',
  ];

  /// A Harmonizer voice's intervals in a scale, highest first.
  static const List<String> _harmonyIntervals = [
    '+Oct',
    '+7th',
    '+6th',
    '+5th',
    '+4th',
    '+3rd',
    '+2nd',
    '-2nd',
    '-3rd',
    '-4th',
    '-5th',
    '-6th',
    '-7th',
    '-Oct',
  ];

  /// A Harmonizer voice's intervals on a chord, highest first; the middle
  /// one is unison.
  static const List<String> _chordIntervals = [
    '+Oct',
    '+5th',
    '+3rd',
    '',
    '-3rd',
    '-5th',
    '-Oct',
  ];

  /// A Harmonizer voice's delays after Off, shortest first.
  static const List<String> _voiceDelays = [
    '1/128',
    '1/64T',
    '1/128D',
    '1/64',
    '1/32T',
    '1/64D',
    '1/32',
    '1/16T',
    '1/32D',
    '1/16',
    '1/8T',
    '1/16D',
    '1/8',
    '1/4T',
    '1/8D',
    '1/4',
    '2/4T',
    '1/4D',
    '2/4',
    '5/8',
    '3/4',
    '4/4',
  ];

  /// The Room reverb's rooms, as the Looper X names them: the four modes,
  /// then the Drum Rack's ER rooms.
  static const List<String> _rooms = [
    'HALL',
    'STADIUM',
    'ROOM',
    'BOX',
    'BOOTH',
    'CLUB',
    'ROOM',
    'SMALL CHAMBER',
    'Med CHAMBER',
    'LARGE CHAMBER',
    'SMALL STUDIO',
    'LARGE STUDIO',
    'SCORING STAGE',
    'PHILHARMONIC',
    'CONCERT HALL',
    'CHURCH',
    'OPERA HOUSE',
    'VINTAGE 1',
    'VINTAGE 2',
  ];

  /// How sure the Smart Tune has to be of a note, as the Looper X names it.
  static const List<String> _trackings = [
    'Unworried',
    'Default',
    'Selective',
    'Picky',
    'Blind',
  ];

  /// The range of notes the Smart Tune looks in, as the Looper X names it.
  static const List<String> _audioTypes = [
    'Very Low',
    'Low',
    'Mid',
    'High',
    'Very High',
  ];

  /// The Mod's modes, as the Looper X names them: the Guitar Rack's three,
  /// then the Studio Rack's tremolo.
  static const List<String> _modModes = [
    'CHORUS',
    'PHASER',
    'FLANGER',
    'Tremolo',
  ];

  /// The Mode delay's modes, as the Looper X names them.
  static const List<String> _delayModes = [
    'DIGI',
    'DIGI L/R',
    'DIGI GRV',
    'DAMPED',
    'DAMPED L/R',
    'DAMPED GRV',
    'RESO LO',
    'RES LO L/R',
    'RES LO GRV',
    'RESO HI',
    'RES HI L/R',
    'RES HI GRV',
    'DRUM',
    'DUB',
  ];

  /// The Rhythmic LPF's LFO periods, longest first, in its rate's order:
  /// whole numbers of quarters, then note values.
  static const List<String> _lfoRates = [
    '8/4',
    '6/4',
    '5/4',
    '4/4',
    '3/4',
    '1/1T',
    '1/2',
    '1/4D',
    '1/2T',
    '1/4',
    '1/8D',
    '1/4T',
    '1/8',
    '1/16D',
    '1/8T',
    '1/16',
  ];
}
