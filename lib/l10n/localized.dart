import 'package:looper_repository/looper_repository.dart'
    show LiveSource, LiveSourceKind, kInstrumentSourceBase;
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/model/stored_track_name.dart';

/// Localized labels for effect modules and parameter keys, track, input and
/// output names, and the audio setup's values.
extension EngineLocalizations on AppLocalizations {
  /// The localized name of the catalogue module [module] (its
  /// `FxModule.name`, which an entry stores as `TrackEffect.module`), or
  /// `null` for a name the catalogue does not have.
  String? fxModuleLabel(String module) => switch (module) {
    'Ambience' => fxModuleAmbience,
    'Amp' => fxModuleAmp,
    'Chorus' => fxModuleChorus,
    'Compressor' => fxModuleCompressor,
    'Degrade' => fxModuleDegrade,
    'Delay' => fxModuleDelay,
    'Distortion' => fxModuleDistortion,
    'Doubler' => fxModuleDoubler,
    'Dub delay' => fxModuleDubDelay,
    'Dub reverb' => fxModuleDubReverb,
    'Four-band EQ' => fxModuleFourBandEq,
    'Harmonizer' => fxModuleHarmonizer,
    'High-pass gate' => fxModuleHighPassGate,
    'Low-pass filter' => fxModuleLowPassFilter,
    'Modulation' => fxModuleModulation,
    'Octaver' => fxModuleOctaver,
    'Overdrive' => fxModuleOverdrive,
    'Parametric EQ' => fxModuleParametricEq,
    'Pitch shift' => fxModulePitchShift,
    'Pumper' => fxModulePumper,
    'Reverb' => fxModuleReverb,
    'Slicer' => fxModuleSlicer,
    'Smart tune' => fxModuleSmartTune,
    'Spring reverb' => fxModuleSpringReverb,
    'Transient' => fxModuleTransient,
    'Vinyl' => fxModuleVinyl,
    'Wah' => fxModuleWah,
    'Whammy' => fxModuleWhammy,
    _ => null,
  };

  /// The name of the built-in parameter whose stable key is [key]; also how
  /// a rack variant renames one (the single mid band of a parametric EQ).
  String fxParamKeyName(String key) => switch (key) {
    'drive' => paramDrive,
    'level' => paramLevel,
    'cutoff' => paramCutoff,
    'resonance' => paramResonance,
    'time' => paramTime,
    'delay_time' => paramTime,
    'delay_time_mode' => paramNoteOrTime(paramTime),
    'delay_ms' => paramInMs(paramTime),
    'delay_mode' => paramMode,
    'delay_freq' => paramFrequency,
    'damp' => paramDamping,
    'lr_ratio' => paramLrRatio,
    'reso' => paramResonance,
    'res_freq' => paramResFreq,
    'oct_high_mode' => paramHighMode,
    'octave_1_vol' => paramOctave1Level,
    'octave_2_vol' => paramOctave2Level,
    'bass' => paramBass,
    'treble' => paramTreble,
    'modern' => paramModern,
    'cabinet' => paramCabinet,
    'voicing' => paramVoicing,
    'mod_mode' => paramMode,
    'studio_mod_mode' => paramMode,
    'length' => paramLength,
    'room' => paramRoom,
    'room_mode' => paramMode,
    'er_room' => paramEarlyRoom,
    'bright' => paramBright,
    'lo_hi' => paramLoHi,
    'tail_er' => paramTailEr,
    'density' => paramDensity,
    'speed' => paramSpeed,
    'scale_root' => paramScaleRoot,
    'scale_type' => paramScaleType,
    'reference' => paramReference,
    'tracking' => paramTracking,
    'audio_type' => paramAudioType,
    'harm_mode' => paramMode,
    'harm_source' => paramChordSource,
    'harm_key' => paramKey,
    'harm_scale' => paramScale,
    'harm_stereo' => paramStereo,
    'lead_level' => paramLeadLevel,
    'harm_level' => paramHarmonyLevel,
    'voice_1' => paramVoice(1),
    'voice_1_interval' => paramVoiceInterval(1),
    'voice_1_chord_interval' => paramVoiceChordInterval(1),
    'voice_1_level' => paramVoiceLevel(1),
    'voice_1_gender' => paramVoiceGender(1),
    'voice_1_pan' => paramVoicePan(1),
    'voice_1_delay' => paramVoiceDelay(1),
    'voice_1_delay_mode' => paramNoteOrTime(paramVoiceDelay(1)),
    'voice_1_delay_ms' => paramInMs(paramVoiceDelay(1)),
    'voice_2' => paramVoice(2),
    'voice_2_interval' => paramVoiceInterval(2),
    'voice_2_chord_interval' => paramVoiceChordInterval(2),
    'voice_2_level' => paramVoiceLevel(2),
    'voice_2_gender' => paramVoiceGender(2),
    'voice_2_pan' => paramVoicePan(2),
    'voice_2_delay' => paramVoiceDelay(2),
    'voice_2_delay_mode' => paramNoteOrTime(paramVoiceDelay(2)),
    'voice_2_delay_ms' => paramInMs(paramVoiceDelay(2)),
    'decay' => paramDecay,
    'volume' => paramVolume,
    'amb_dub_mix' => paramAmbDubMix,
    'feedback' => paramFeedback,
    'mix' => paramMix,
    'rate' => paramRate,
    'depth' => paramDepth,
    'shift' => paramShift,
    'tone' => paramTone,
    'size' => paramSize,
    'damping' => paramDamping,
    'mode' => paramMode,
    'formants' => paramFormants,
    'whammy_range' => paramRange,
    'pumper_rate' => paramRate,
    'pumper_time_mode' => paramNoteOrTime(paramRate),
    'pumper_hz' => paramInHz(paramRate),
    'slicer_pattern' => paramPattern,
    'slicer_step' => paramStep,
    'slicer_time_mode' => paramNoteOrTime(paramStep),
    'slicer_ms' => paramInMs(paramStep),
    'lfo_depth' => paramLfoDepth,
    'lfo_rate' => paramLfoRate,
    'lfo_time_mode' => paramNoteOrTime(paramLfoRate),
    'lfo_hz' => paramInHz(paramLfoRate),
    'low_cut' => paramLowCut,
    'low_gain' => paramLowGain,
    'low_freq' => paramLowFreq,
    'low_q' => paramLowQ,
    'lo_mid_gain' => paramLoMidGain,
    'lo_mid_freq' => paramLoMidFreq,
    'lo_mid_q' => paramLoMidQ,
    'hi_mid_gain' => paramHiMidGain,
    'hi_mid_freq' => paramHiMidFreq,
    'hi_mid_q' => paramHiMidQ,
    'high_gain' => paramHighGain,
    'high_freq' => paramHighFreq,
    'high_q' => paramHighQ,
    'high_cut' => paramHighCut,
    'air_gain' => paramAirGain,
    'layout' => paramEqLayout,
    'mid_gain' => paramMidGain,
    'mid_freq' || 'dub_mid_freq' => paramMidFreq,
    'mid_q' => paramMidQ,
    'threshold' => paramThreshold,
    'ratio' => paramRatio,
    'attack' => paramAttack,
    'release' => paramRelease,
    'makeup' => paramMakeup,
    'attack_length' => paramAttackLength,
    'sustain' => paramSustain,
    'highpass' => paramHighpass,
    'gate_threshold' => paramGateThreshold,
    'gate_release' => paramGateRelease,
    'gate_detector' => paramGateDetector,
    'separation' => paramSeparation,
    'pedal' => paramPedal,
    'frequency' => paramFrequency,
    'noise' => paramNoise,
    'noise_tone' => paramNoiseTone,
    'filter' => paramFilter,
    _ => key,
  };

  String displayTrackName(String name, int channel) =>
      name == storedDefaultTrackName(channel)
      ? defaultTrackName(channel + 1)
      : name;

  /// What to CALL track [channel], given the rig's [names] — the one resolver
  /// every surface that names a track goes through (#526).
  ///
  /// [displayTrackName] answers the same question but only once the caller has
  /// already found the name, which is why half the app was still printing an
  /// ordinal: the pedal target list, the MIDI-learn labels, the FX bus title
  /// and the rename dialog all had a channel and no list, so they said "Track
  /// 3" while the stage beside them said RHYTHM. This takes the channel and
  /// the list, so having one is enough.
  ///
  /// Out-of-range channels fall back rather than throw: a stale binding names
  /// a track the rig no longer has, and a row that still has to say what it
  /// used to drive is better than a crash.
  String trackName(List<String> names, int channel) => displayTrackName(
    channel >= 0 && channel < names.length
        ? names[channel]
        : storedDefaultTrackName(channel),
    channel,
  );

  /// Track [channel]'s name with its number before it (`2 BOOM`); a default
  /// name already carries it (`TRACK 7`).
  String numberedTrackName(List<String> names, int channel) {
    final name = trackName(names, channel);
    return name == defaultTrackName(channel + 1)
        ? name
        : '${channel + 1} $name';
  }

  /// What to CALL hardware input [input], given the rig's [names] — the
  /// input-side twin of [trackName], and for the same reason: two surfaces
  /// disagreeing about what an input is called is exactly the bug track names
  /// already had (#526).
  ///
  /// An unnamed socket falls back to its full ordinal (`Input 2`). A session
  /// saved on an eight-in rig still names Input 6 when reopened on a two-in
  /// one, where that source is unavailable.
  ///
  /// An instrument source (#1197) is named from [sources]
  /// (`LooperState.liveSources`): an instrument by its name, a removed one
  /// whose recording a track still routes as `Removed instrument (name)`, and
  /// a slot neither names by its ordinal (`Instrument 3`).
  String inputName(
    Map<int, String> names,
    int input, {
    List<LiveSource> sources = const [],
  }) {
    if (input >= kInstrumentSourceBase) {
      final slot = input - kInstrumentSourceBase;
      for (final source in sources) {
        if (source.source != input || source.name.isEmpty) continue;
        return switch (source.kind) {
          LiveSourceKind.removedInstrument => routingRemovedInstrument(
            source.name,
          ),
          LiveSourceKind.instrument || LiveSourceKind.device => source.name,
        };
      }
      return routingInstrumentOrdinal(slot + 1);
    }
    final given = names[input] ?? '';
    return given.isNotEmpty ? given : routingInputOrdinal(input + 1);
  }

  /// The jacks destination [bus] drives on a device with [channels] outputs.
  ///
  /// A destination is the stereo pair `2*bus` and `2*bus + 1`. An odd-channel
  /// device leaves the last destination holding a single jack, and it is
  /// labelled as one rather than promising a socket the interface has not got.
  String outputBusLabel(int bus, {required int channels}) =>
      2 * bus + 1 < channels
      ? outputPairLabel(2 * bus + 1, 2 * bus + 2)
      : outputSingleLabel(2 * bus + 1);

  /// What to CALL destination [bus], given the rig's [names] — the output-side
  /// twin of [inputName], and for the same reason.
  ///
  /// An unnamed destination falls back to its full jack label (`Outputs 1–2`
  /// or `Output 5` for an odd final jack).
  String outputName(Map<int, String> names, int bus, {required int channels}) {
    final given = names[bus] ?? '';
    if (given.isNotEmpty) return given;
    return outputBusLabel(bus, channels: channels);
  }

  String sampleRateKhzLabel(int rate) {
    final khz = rate / 1000;
    final text = khz == khz.roundToDouble()
        ? khz.toStringAsFixed(0)
        : khz.toStringAsFixed(1);
    return sampleRateKhz(text);
  }

  String sampleRateNote(int rate) => switch (rate) {
    44100 => sampleRateNoteCd,
    48000 => sampleRateNoteStudio,
    96000 => sampleRateNoteHiRes,
    _ => '',
  };

  String setupBlurb(int step) => switch (step) {
    0 => setupBlurbEngine,
    1 => setupBlurbInput,
    _ => setupBlurbReady,
  };
}
