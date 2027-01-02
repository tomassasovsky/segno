import 'dart:ffi';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';

/// The number of instrument slots, mirroring the native `LE_MAX_INSTRUMENTS`.
const int kMaxInstruments = LE_MAX_INSTRUMENTS;

/// The source index of instrument slot 0: slot `k` is source
/// `kInstrumentSourceBase + k` wherever a source is named (monitors, lane
/// routing, meters). Mirrors the native `LE_INSTRUMENT_SOURCE_BASE`.
const int kInstrumentSourceBase = LE_INSTRUMENT_SOURCE_BASE;

/// The size of the source index space, mirroring the native `LE_MAX_SOURCES`:
/// the device channels `[0, kMaxChannels)` and the instrument slots
/// `[kInstrumentSourceBase, kMaxSources)`. Lane inputs and live monitors take
/// any source; trim and stereo pairs stay on the device channels.
const int kMaxSources = LE_MAX_SOURCES;

/// The samples in one wavetable frame.
const int kWavetableFrame = LE_WAVETABLE_FRAME;

/// The most frames a wavetable holds.
const int kWavetableFramesMax = LE_WAVETABLE_FRAMES_MAX;

/// The settings each sample player zone carries, in the native
/// `le_sampler_zone_setting` order.
final int kSamplerZoneSettings =
    le_sampler_zone_setting.LE_SAMPLER_ZONE_SETTINGS.value;

/// The most zones one sample player holds.
const int kSamplerZonesMax = LE_SAMPLER_ZONES_MAX;

/// The most frames one zone's sample holds.
const int kSamplerFramesMax = LE_SAMPLER_FRAMES_MAX;

/// The most transient markers one zone's sample holds.
const int kSamplerMarkersMax = LE_SAMPLER_MARKERS_MAX;

/// The most warp markers one zone holds.
const int kSamplerWarpPointsMax = LE_SAMPLER_WARP_POINTS_MAX;

/// How a warped zone follows the song's tempo, in the native
/// `le_sampler_warp_mode` order.
enum SampleWarpMode {
  /// In segments, each at the note's pitch.
  beats,

  /// By the speed the sample is read at, whatever the note.
  rePitch,
}

/// What fills the time a segment leaves when the song is slower than the
/// sample, in the native `le_sampler_warp_repeat` order.
enum SampleWarpRepeat {
  /// Silence.
  off,

  /// The segment's second half, over again.
  forward,

  /// The segment's second half, back and forth.
  backAndForth,
}

/// How a zone's sample follows the song's tempo.
@immutable
final class InstrumentSampleWarp {
  /// A warp whose [frames] fall on [beats].
  const new({
    required this.mode,
    required this.frames,
    required this.beats,
    this.repeat = SampleWarpRepeat.off,
    this.grid = 0,
    this.envelope = 1,
    this.onsets = const [],
  });

  /// How it follows.
  final SampleWarpMode mode;

  /// What fills the time a segment leaves.
  final SampleWarpRepeat repeat;

  /// A segment's length in beats, or 0 for one from each of [onsets] to
  /// the next.
  final double grid;

  /// 0..1: how long a segment takes to die away, or 1 to hold its level.
  final double envelope;

  /// The warp markers, 2 to [kSamplerWarpPointsMax]: frames, ascending.
  final List<double> frames;

  /// The beat each of [frames] falls on, ascending.
  final List<double> beats;

  /// Where the sample's notes and hits start, frames, ascending within the
  /// sample.
  final List<int> onsets;

  /// Whether the engine takes the warp for a sample of [length] frames.
  bool isValidFor(int length) =>
      frames.length >= 2 &&
      frames.length <= kSamplerWarpPointsMax &&
      frames.length == beats.length &&
      _ascending(frames) &&
      _ascending(beats) &&
      grid >= 0 &&
      grid <= 64 &&
      envelope >= 0 &&
      envelope <= 1 &&
      onsets.length <= kSamplerMarkersMax &&
      _ascending(onsets) &&
      (onsets.isEmpty || (onsets.first >= 0 && onsets.last <= length));

  static bool _ascending(List<num> values) {
    for (var i = 0; i < values.length; i++) {
      if (!values[i].isFinite) return false;
      if (i > 0 && values[i] <= values[i - 1]) return false;
    }
    return true;
  }
}

/// One zone a sample player plays: its [kSamplerZoneSettings] settings in
/// the zone order (`le_sampler_zone_setting`), its sample, interleaved,
/// in exactly one of [int16] and [float32], and the sample's transient
/// [markers].
@immutable
final class InstrumentSampleZone {
  /// A zone of [channels] (1 or 2) channels at [sampleRate].
  const new({
    required this.settings,
    required this.channels,
    required this.sampleRate,
    this.int16,
    this.float32,
    this.markers = const [],
    this.warp,
  });

  /// The zone's settings, [kSamplerZoneSettings] of them.
  final List<double> settings;

  /// The sample as 16-bit integers, interleaved.
  final Int16List? int16;

  /// The sample as floats in -1..1, interleaved.
  final Float32List? float32;

  /// The sample's channels, 1 or 2.
  final int channels;

  /// The sample's rate in Hz.
  final double sampleRate;

  /// The sample's transient markers, frames in ascending order within
  /// 0..[frames]: Snap moves the start, the end and the loop's start to
  /// them.
  final List<int> markers;

  /// How the sample follows the song's tempo, unless the device plays it
  /// backward; null plays it as it is.
  final InstrumentSampleWarp? warp;

  /// The sample's frames.
  int get frames => (int16?.length ?? float32?.length ?? 0) ~/ channels;

  /// Whether the engine takes the zone: its settings all finite and of the
  /// right count, one sample of whole frames, 1 or 2 channels, a rate,
  /// markers in order within the sample, and a [warp] it can follow.
  bool get isValid {
    return settings.length == kSamplerZoneSettings &&
        settings.every((v) => v.isFinite) &&
        sampleRate > 0 &&
        sampleRate < 1e7 &&
        _sampleValid(int16, float32, channels, markers) &&
        (warp?.isValidFor(frames) ?? true);
  }
}

/// Whether the engine takes a sample: one of [int16] and [float32], of
/// whole frames of [channels] (1 or 2) channels, at most
/// [kSamplerFramesMax] of them, and at most [kSamplerMarkersMax] [markers]
/// in ascending order within 0..frames.
bool _sampleValid(
  Int16List? int16,
  Float32List? float32,
  int channels,
  List<int> markers,
) {
  final length = int16?.length ?? float32?.length ?? 0;
  if (!(channels == 1 || channels == 2) ||
      (int16 == null) == (float32 == null) ||
      length == 0 ||
      length % channels != 0 ||
      length ~/ channels > kSamplerFramesMax ||
      markers.length > kSamplerMarkersMax) {
    return false;
  }
  final frames = length ~/ channels;
  var last = 0;
  for (final m in markers) {
    if (m < last || m > frames) return false;
    last = m;
  }
  return true;
}

/// The most pads a device plays samples on, Impulse's eight (the native
/// `LE_PADS_MAX`).
const int kPadsMax = 8;

/// The settings each of Impulse's pads takes, in the native
/// `le_impulse_param` order from `LE_IMP_PAD_INDEX(pad, 0)`.
const int kImpulsePadFields = LE_IMP_PAD_FIELDS;

/// One pad's sample, for Impulse or the Drum Sampler: the sample, interleaved,
/// in exactly one of [int16] and [float32], the frames it plays from [start] to
/// [end], and its transient [markers], where its slices start.
@immutable
final class PadSample {
  /// The sample of pad [pad] (0..7), of [channels] (1 or 2) channels at
  /// [sampleRate].
  const new({
    required this.pad,
    required this.start,
    required this.end,
    required this.channels,
    required this.sampleRate,
    this.int16,
    this.float32,
    this.markers = const [],
  });

  /// The pad, 0..7.
  final int pad;

  /// The frame it plays from.
  final double start;

  /// The frame it plays to.
  final double end;

  /// The sample as 16-bit integers, interleaved.
  final Int16List? int16;

  /// The sample as floats in -1..1, interleaved.
  final Float32List? float32;

  /// The sample's channels, 1 or 2.
  final int channels;

  /// The sample's rate in Hz.
  final int sampleRate;

  /// The frames where the sample's slices start, ascending within
  /// 0..[frames], the last its end; none plays slices of 22.5 ms.
  final List<int> markers;

  /// The sample's frames.
  int get frames => (int16?.length ?? float32?.length ?? 0) ~/ channels;

  /// Whether the engine takes it: a pad in 0..7, finite frames to play, a
  /// rate, and a sample and markers the sample player would take.
  bool get isValid =>
      pad >= 0 &&
      pad < kPadsMax &&
      start.isFinite &&
      end.isFinite &&
      sampleRate > 0 &&
      sampleRate < 10000000 &&
      _sampleValid(int16, float32, channels, markers);
}

/// The notes one chord note-on carries, mirroring the native
/// `LE_INST_CHORD_NOTES`.
const int kMaxChordNotes = LE_INST_CHORD_NOTES;

/// The engine's MIDI input ports, mirroring the native `LE_MAX_MIDI_PORTS`.
const int kMaxMidiPorts = LE_MAX_MIDI_PORTS;

/// Remaps per instrument, mirroring the native `LE_INST_MAX_REMAPS`.
const int kMaxInstrumentRemaps = LE_INST_MAX_REMAPS;

/// Notes one remap plays, mirroring the native `LE_INST_REMAP_NOTES`.
const int kMaxRemapNotes = LE_INST_REMAP_NOTES;

/// The most effects one instrument slot takes (`LE_INST_FX_MAX`).
const int kInstrumentEffectsMax = LE_INST_FX_MAX;

/// An effect an instrument slot plays through (SEG-109). Mirrors the native
/// `LE_INST_FX_*` ids; [params] is the effect's parameter count, its native
/// `le_ifx_<effect>_param` order being the order its values go in, On first.
enum InstrumentEffect {
  /// A chain's volume and pan (`le_ifx_mixer_param`).
  mixer(LE_INST_FX_MIXER),

  /// Saturator (`le_ifx_saturator_param`).
  saturator(LE_INST_FX_SATURATOR),

  /// Delay (`le_ifx_delay_param`).
  delay(LE_INST_FX_DELAY),

  /// Reverb (`le_ifx_reverb_param`).
  reverb(LE_INST_FX_REVERB),

  /// Channel EQ (`le_ifx_channel_eq_param`).
  channelEq(LE_INST_FX_CHANNEL_EQ),

  /// Chorus-Ensemble (`le_ifx_chorus_param`).
  chorus(LE_INST_FX_CHORUS),

  /// Phaser-Flanger (`le_ifx_phaser_param`).
  phaser(LE_INST_FX_PHASER),

  /// Limiter (`le_ifx_limiter_param`).
  limiter(LE_INST_FX_LIMITER),

  /// EQ Eight (`le_ifx_eq_eight_param`).
  eqEight(LE_INST_FX_EQ_EIGHT),

  /// Utility (`le_ifx_utility_param`).
  utility(LE_INST_FX_UTILITY),

  /// Compressor (`le_ifx_compressor_param`).
  compressor(LE_INST_FX_COMPRESSOR),

  /// Drum Buss (`le_ifx_drum_buss_param`).
  drumBuss(LE_INST_FX_DRUM_BUSS),

  /// Echo (`le_ifx_echo_param`).
  echo(LE_INST_FX_ECHO),

  /// Redux (`le_ifx_redux_param`).
  redux(LE_INST_FX_REDUX),

  /// Glue Compressor (`le_ifx_glue_param`).
  glueCompressor(LE_INST_FX_GLUE),

  /// EQ Three (`le_ifx_eq_three_param`).
  eqThree(LE_INST_FX_EQ_THREE),

  /// Hybrid Reverb (`le_ifx_hybrid_param`).
  hybridReverb(LE_INST_FX_HYBRID),

  /// Overdrive (`le_ifx_overdrive_param`).
  overdrive(LE_INST_FX_OVERDRIVE),

  /// Pedal (`le_ifx_pedal_param`).
  pedal(LE_INST_FX_PEDAL),

  /// the older Chorus (`le_ifx_old_chorus_param`).
  oldChorus(LE_INST_FX_OLD_CHORUS),

  /// Auto Pan (`le_ifx_auto_pan_param`).
  autoPan(LE_INST_FX_AUTO_PAN),

  /// Shifter (`le_ifx_shifter_param`).
  shifter(LE_INST_FX_SHIFTER),

  /// Auto Filter (`le_ifx_auto_filter_param`).
  autoFilter(LE_INST_FX_AUTO_FILTER),

  /// the older Auto Filter (`le_ifx_old_auto_filter_param`).
  oldAutoFilter(LE_INST_FX_OLD_AUTO_FILTER),

  /// Multiband Dynamics (`le_ifx_multiband_param`).
  multibandDynamics(LE_INST_FX_MULTIBAND),

  /// Grain Delay (`le_ifx_grain_delay_param`).
  grainDelay(LE_INST_FX_GRAIN_DELAY),

  /// Erosion (`le_ifx_erosion_param`).
  erosion(LE_INST_FX_EROSION),

  /// Dynamic Tube (`le_ifx_tube_param`).
  dynamicTube(LE_INST_FX_TUBE),

  /// Vinyl Distortion (`le_ifx_vinyl_param`).
  vinylDistortion(LE_INST_FX_VINYL),

  /// Gate (`le_ifx_gate_param`).
  gate(LE_INST_FX_GATE),

  /// The older Flanger (`le_ifx_old_flanger_param`).
  oldFlanger(LE_INST_FX_OLD_FLANGER),

  /// The older Phaser (`le_ifx_old_phaser_param`).
  oldPhaser(LE_INST_FX_OLD_PHASER),

  /// The older Redux (`le_ifx_old_redux_param`).
  oldRedux(LE_INST_FX_OLD_REDUX),

  /// Filter Delay (`le_ifx_filter_delay_param`).
  filterDelay(LE_INST_FX_FILTER_DELAY),

  /// Roar (`le_ifx_roar_param`).
  roar(LE_INST_FX_ROAR),

  /// Spectral Time (`le_ifx_spectral_time_param`).
  spectralTime(LE_INST_FX_SPECTRAL_TIME),

  /// Vocoder (`le_ifx_vocoder_param`).
  vocoder(LE_INST_FX_VOCODER),

  /// Resonators (`le_ifx_resonators_param`).
  resonators(LE_INST_FX_RESONATORS),

  /// Corpus (`le_ifx_corpus_param`).
  corpus(LE_INST_FX_CORPUS),

  /// Beat Repeat (`le_ifx_beat_repeat_param`).
  beatRepeat(LE_INST_FX_BEAT_REPEAT),

  /// Spectral Resonator (`le_ifx_spectral_resonator_param`).
  spectralResonator(LE_INST_FX_SPECTRAL_RESONATOR);

  new(this.id);

  /// The native effect id.
  final int id;

  /// How many parameters the effect takes.
  int get params => switch (this) {
    mixer => le_ifx_mixer_param.LE_IFX_MIXER_PARAMS.value,
    saturator => le_ifx_saturator_param.LE_IFX_SAT_PARAMS.value,
    delay => le_ifx_delay_param.LE_IFX_DELAY_PARAMS.value,
    reverb => le_ifx_reverb_param.LE_IFX_REVERB_PARAMS.value,
    channelEq => le_ifx_channel_eq_param.LE_IFX_CEQ_PARAMS.value,
    chorus => le_ifx_chorus_param.LE_IFX_CHO_PARAMS.value,
    phaser => le_ifx_phaser_param.LE_IFX_PHA_PARAMS.value,
    limiter => le_ifx_limiter_param.LE_IFX_LIM_PARAMS.value,
    eqEight => le_ifx_eq_eight_param.LE_IFX_EQ8_PARAMS.value,
    utility => le_ifx_utility_param.LE_IFX_UTL_PARAMS.value,
    compressor => le_ifx_compressor_param.LE_IFX_CMP_PARAMS.value,
    drumBuss => le_ifx_drum_buss_param.LE_IFX_DB_PARAMS.value,
    echo => le_ifx_echo_param.LE_IFX_ECHO_PARAMS.value,
    redux => le_ifx_redux_param.LE_IFX_RDX_PARAMS.value,
    glueCompressor => le_ifx_glue_param.LE_IFX_GLU_PARAMS.value,
    eqThree => le_ifx_eq_three_param.LE_IFX_EQ3_PARAMS.value,
    hybridReverb => le_ifx_hybrid_param.LE_IFX_HYBRID_PARAMS.value,
    overdrive => le_ifx_overdrive_param.LE_IFX_OVD_PARAMS.value,
    pedal => le_ifx_pedal_param.LE_IFX_PED_PARAMS.value,
    oldChorus => le_ifx_old_chorus_param.LE_IFX_OCH_PARAMS.value,
    autoPan => le_ifx_auto_pan_param.LE_IFX_APN_PARAMS.value,
    shifter => le_ifx_shifter_param.LE_IFX_SHF_PARAMS.value,
    autoFilter => le_ifx_auto_filter_param.LE_IFX_AFL_PARAMS.value,
    oldAutoFilter => le_ifx_old_auto_filter_param.LE_IFX_OAF_PARAMS.value,
    multibandDynamics => le_ifx_multiband_param.LE_IFX_MBD_PARAMS.value,
    grainDelay => le_ifx_grain_delay_param.LE_IFX_GDL_PARAMS.value,
    erosion => le_ifx_erosion_param.LE_IFX_ERO_PARAMS.value,
    dynamicTube => le_ifx_tube_param.LE_IFX_TUB_PARAMS.value,
    vinylDistortion => le_ifx_vinyl_param.LE_IFX_VNL_PARAMS.value,
    gate => le_ifx_gate_param.LE_IFX_GAT_PARAMS.value,
    oldFlanger => le_ifx_old_flanger_param.LE_IFX_OFL_PARAMS.value,
    oldPhaser => le_ifx_old_phaser_param.LE_IFX_OPH_PARAMS.value,
    oldRedux => le_ifx_old_redux_param.LE_IFX_ORX_PARAMS.value,
    filterDelay => le_ifx_filter_delay_param.LE_IFX_FDL_PARAMS.value,
    roar => le_ifx_roar_param.LE_IFX_ROA_PARAMS.value,
    spectralTime => le_ifx_spectral_time_param.LE_IFX_SPT_PARAMS.value,
    vocoder => le_ifx_vocoder_param.LE_IFX_VOC_PARAMS.value,
    resonators => le_ifx_resonators_param.LE_IFX_RSN_PARAMS.value,
    corpus => le_ifx_corpus_param.LE_IFX_CRP_PARAMS.value,
    beatRepeat => le_ifx_beat_repeat_param.LE_IFX_BRP_PARAMS.value,
    spectralResonator =>
      le_ifx_spectral_resonator_param.LE_IFX_SRS_PARAMS.value,
  };
}

/// A sound an effect plays, such as an impulse response.
@immutable
final class InstrumentEffectSound {
  /// [samples], one channel after another, of [channels] at [sampleRate].
  const new({
    required this.samples,
    required this.channels,
    required this.sampleRate,
  });

  /// The samples: every frame of the first channel, then of the next.
  final Float32List samples;

  /// 1, 2, or 4: what the left input gives the left and the right, then what
  /// the right input gives them.
  final int channels;

  /// Frames a second.
  final int sampleRate;

  /// How many frames each channel has.
  int get frames => samples.length ~/ channels;
}

/// An effect and the value of each of its parameters.
@immutable
final class InstrumentEffectValues {
  /// [effect] with [values], playing [sound].
  const new(this.effect, this.values, {this.sound});

  /// The effect.
  final InstrumentEffect effect;

  /// Its parameters, in its native order, On first.
  final List<double> values;

  /// The sound it plays; null for none. Only Hybrid Reverb takes one.
  final InstrumentEffectSound? sound;

  /// Whether [values] is one number for each of the effect's parameters.
  bool get isComplete =>
      values.length == effect.params && !values.any((v) => v.isNaN);
}

/// A device an instrument slot plays instead of a patch (SEG-109): a
/// synthesizer with its own parameters, rendered in stereo. Mirrors the
/// native `LE_INST_DEVICE_*` ids; [params] is the device's parameter count,
/// its native `le_<device>_param` order being the order
/// `InstrumentHost.setInstrumentDevice` takes the values in.
enum InstrumentDevice {
  /// Drift (`le_drift_param`).
  drift(LE_INST_DEVICE_DRIFT),

  /// Operator (`le_operator_param`).
  operator(LE_INST_DEVICE_OPERATOR),

  /// Meld (`le_meld_param`).
  meld(LE_INST_DEVICE_MELD),

  /// Analog (`le_analog_param`).
  analog(LE_INST_DEVICE_ANALOG),

  /// Electric (`le_electric_param`).
  electric(LE_INST_DEVICE_ELECTRIC),

  /// Tension (`le_tension_param`).
  tension(LE_INST_DEVICE_TENSION),

  /// Collision (`le_collision_param`).
  collision(LE_INST_DEVICE_COLLISION),

  /// Wavetable (`le_wavetable_param`).
  wavetable(LE_INST_DEVICE_WAVETABLE),

  /// The sample player, for Simpler and Sampler presets
  /// (`le_sampler_param`). It plays the zones
  /// `InstrumentHost.setInstrumentSamples` gives its slot.
  sampler(LE_INST_DEVICE_SAMPLER),

  /// The drum pads, for Impulse presets (`le_impulse_param`). They play the
  /// pad samples `InstrumentHost.setPadSamples` gives their slot.
  impulse(LE_INST_DEVICE_IMPULSE),

  /// Several instruments side by side, for racks: it takes no values, and
  /// plays the chains `InstrumentHost.setInstrumentRack` gives its slot.
  rack(LE_INST_DEVICE_RACK),

  /// Live's Drum Sampler (`le_drum_sampler_param`). It plays the sample of
  /// pad 0 `InstrumentHost.setPadSamples` gives its slot.
  drumSampler(LE_INST_DEVICE_DRUM_SAMPLER);

  new(this.id);

  /// The native device id.
  final int id;

  /// How many parameters the device takes.
  int get params => switch (this) {
    drift => le_drift_param.LE_DRIFT_PARAMS.value,
    operator => le_operator_param.LE_OPERATOR_PARAMS.value,
    meld => le_meld_param.LE_MELD_PARAMS.value,
    analog => le_analog_param.LE_ANALOG_PARAMS.value,
    electric => le_electric_param.LE_ELECTRIC_PARAMS.value,
    tension => le_tension_param.LE_TENSION_PARAMS.value,
    collision => le_collision_param.LE_COLLISION_PARAMS.value,
    wavetable => le_wavetable_param.LE_WT_PARAMS.value,
    sampler => le_sampler_param.LE_SAMPLER_PARAMS.value,
    impulse => le_impulse_param.LE_IMPULSE_PARAMS.value,
    rack => 0,
    drumSampler => le_drum_sampler_param.LE_DRUM_SAMPLER_PARAMS.value,
  };
}

/// The most note effects one chain has (`LE_NOTE_FX_MAX`).
const int kNoteEffectsMax = LE_NOTE_FX_MAX;

/// What a rack's chain may play its notes through before its instrument.
/// Mirrors the native `LE_NOTE_FX_*` ids.
enum InstrumentNoteEffect {
  /// Velocity (`le_nfx_velocity_param`).
  velocity(LE_NOTE_FX_VELOCITY),

  /// Chord (`le_nfx_chord_param`).
  chord(LE_NOTE_FX_CHORD),

  /// Pitch (`le_nfx_pitch_param`).
  pitch(LE_NOTE_FX_PITCH),

  /// Scale (`le_nfx_scale_param`).
  scale(LE_NOTE_FX_SCALE),

  /// Random (`le_nfx_random_param`).
  random(LE_NOTE_FX_RANDOM),

  /// Arpeggiator (`le_nfx_arp_param`).
  arpeggiator(LE_NOTE_FX_ARPEGGIATOR),

  /// Note Length (`le_nfx_length_param`).
  noteLength(LE_NOTE_FX_LENGTH);

  new(this.id);

  /// The native effect id.
  final int id;

  /// How many parameters it takes.
  int get params => switch (this) {
    velocity => le_nfx_velocity_param.LE_NFX_VEL_PARAMS.value,
    chord => le_nfx_chord_param.LE_NFX_CHORD_PARAMS.value,
    pitch => le_nfx_pitch_param.LE_NFX_PITCH_PARAMS.value,
    scale => le_nfx_scale_param.LE_NFX_SCALE_PARAMS.value,
    random => le_nfx_random_param.LE_NFX_RANDOM_PARAMS.value,
    arpeggiator => le_nfx_arp_param.LE_NFX_ARP_PARAMS.value,
    noteLength => le_nfx_length_param.LE_NFX_LENGTH_PARAMS.value,
  };
}

/// A note effect and the value of each of its parameters.
@immutable
final class InstrumentNoteEffectValues {
  /// [effect] with [values].
  const new(this.effect, this.values);

  /// The effect.
  final InstrumentNoteEffect effect;

  /// Its parameters, in its native order.
  final List<double> values;

  /// Whether [values] is one number for each of the effect's parameters.
  bool get isComplete =>
      values.length == effect.params && !values.any((v) => v.isNaN);
}

/// The most chains one rack holds, its returns and the chains of the racks
/// inside it included (`LE_INST_CHAINS_MAX`).
const int kRackChainsMax = LE_INST_CHAINS_MAX;

/// The most returns one rack has (`LE_INST_SENDS_MAX`).
const int kRackReturnsMax = LE_INST_SENDS_MAX;

/// The keys or velocities a rack's chain plays, [low] to [high]: at their
/// own velocity from [fadeLow] to [fadeHigh], and softer towards the ends.
@immutable
final class InstrumentRange {
  /// A range, whole unless it says otherwise.
  const new({
    this.low = 0,
    this.high = 127,
    this.fadeLow = 0,
    this.fadeHigh = 127,
  });

  /// The lowest it plays, 0..127.
  final int low;

  /// The highest it plays, 0..127.
  final int high;

  /// The lowest it plays at full velocity.
  final int fadeLow;

  /// The highest it plays at full velocity.
  final int fadeHigh;

  /// Whether the engine takes it.
  bool get isValid =>
      low >= 0 &&
      low <= fadeLow &&
      fadeLow <= fadeHigh &&
      fadeHigh <= high &&
      high <= 127;
}

/// What makes a rack's chain a pad: the one key it answers.
@immutable
final class InstrumentPad {
  /// A pad on the key [note], playing [plays].
  const new({required this.note, required this.plays, this.choke = 0});

  /// The key it answers, 0..127.
  final int note;

  /// The note it plays its instrument at, 0..127.
  final int plays;

  /// Its group, 1..16: a pad of it silences the others. 0 for none.
  final int choke;

  /// Whether the engine takes it.
  bool get isValid =>
      _inRange(note, 0, 127) &&
      _inRange(plays, 0, 127) &&
      _inRange(choke, 0, LE_INST_CHOKE_GROUPS);
}

/// One chain of a rack: an instrument, or the rack its own chains name, with
/// its effects and what it plays; or a return, which plays what the others
/// send it (`le_inst_chain`).
@immutable
final class InstrumentRackChain {
  /// A chain playing [device] with [values].
  const new({
    required InstrumentDevice this.device,
    this.rack,
    this.values = const [],
    this.zones = const [],
    this.samples = const [],
    this.wavetables = const [],
    this.effects = const [],
    this.noteEffects = const [],
    this.modulation,
    this.pressure,
    this.slide,
    this.pad,
    this.keys = const InstrumentRange(),
    this.velocities = const InstrumentRange(),
    this.out,
    this.sends = const [],
  });

  /// A return of the rack that is chain [rack].
  const new returning({
    this.rack,
    this.effects = const [],
    this.out,
    this.sends = const [],
  }) : device = null,
       values = const [],
       zones = const [],
       samples = const [],
       wavetables = const [],
       noteEffects = const [],
       modulation = null,
       pressure = null,
       slide = null,
       pad = null,
       keys = const InstrumentRange(),
       velocities = const InstrumentRange();

  /// Its instrument, [InstrumentDevice.rack] for a rack of the chains that
  /// name it, or null for a return.
  final InstrumentDevice? device;

  /// The chain, by its place in the list, that is the rack this is in; null
  /// for the slot's own rack. It comes before this one.
  final int? rack;

  /// Its instrument's values, as `InstrumentHost.setInstrumentDevice` takes
  /// them.
  final List<double> values;

  /// The zones a sample player plays.
  final List<InstrumentSampleZone> zones;

  /// The pads' samples Impulse or the Drum Sampler plays.
  final List<PadSample> samples;

  /// The wavetables Wavetable's oscillators play, in their order; an empty
  /// one plays the built-in table.
  final List<Float32List> wavetables;

  /// Its effects in series, its volume and pan last.
  final List<InstrumentEffectValues> effects;

  /// The bytes of the [zones], [samples] and [wavetables]: those that share
  /// samples hold them once.
  int get sampleBytes =>
      (Set<TypedData>.identity()
            ..addAll(zones.map((zone) => zone.int16 ?? zone.float32!))
            ..addAll(samples.map((pad) => pad.int16 ?? pad.float32!))
            ..addAll(wavetables))
          .fold(0, (sum, held) => sum + held.lengthInBytes);

  /// What its notes pass before its instrument, in series.
  final List<InstrumentNoteEffectValues> noteEffects;

  /// Where its instrument's modulation wheel rests, 0..1; null for where that
  /// of the rack it is in does. A wheel above it takes its place.
  final double? modulation;

  /// Where its instrument's pressure rests, as [modulation].
  final double? pressure;

  /// The slide its instrument's notes have, as [modulation].
  final double? slide;

  /// The key a pad answers; null for a chain that plays [keys] and
  /// [velocities].
  final InstrumentPad? pad;

  /// The keys it plays.
  final InstrumentRange keys;

  /// The velocities it plays.
  final InstrumentRange velocities;

  /// The return it plays into, by its place among its rack's; null for the
  /// rack's own sound.
  final int? out;

  /// The gain it sends each of its rack's returns, in their order, 0..4;
  /// those it leaves out get nothing.
  final List<double> sends;

  /// Whether every part of it is one the engine takes, alone.
  bool get isValid =>
      values.length == (device?.params ?? 0) &&
      !values.any((v) => v.isNaN) &&
      zones.length <= kSamplerZonesMax &&
      zones.every((zone) => zone.isValid) &&
      samples.length <= kPadsMax &&
      samples.every((sample) => sample.isValid) &&
      wavetables.length <= 2 &&
      wavetables.every(_tableValid) &&
      effects.length <= kInstrumentEffectsMax &&
      effects.every((effect) => effect.isComplete) &&
      noteEffects.length <= kNoteEffectsMax &&
      noteEffects.every((effect) => effect.isComplete) &&
      [
        modulation,
        pressure,
        slide,
      ].every((rest) => rest == null || (rest >= 0 && rest <= 1)) &&
      (pad?.isValid ?? true) &&
      keys.isValid &&
      velocities.isValid &&
      sends.length <= kRackReturnsMax &&
      sends.every((gain) => gain >= 0 && gain <= 4);
}

/// Whether [samples] are whole frames of a wavetable, and not too many.
bool _tableValid(Float32List samples) =>
    samples.length % kWavetableFrame == 0 &&
    samples.length <= kWavetableFrame * kWavetableFramesMax;

/// What a remap matches.
enum MidiRemapKind {
  /// A note number (Note On starts the chord, its Note Off releases it).
  note,

  /// A controller number (64 and above starts the chord, below 64 releases).
  controller,
}

/// One remap: a MIDI note or controller that plays [notes] (a chord with one
/// identity) on its instrument instead of the message's ordinary handling.
@immutable
class InstrumentRemap {
  /// Creates an [InstrumentRemap].
  const new({
    required this.port,
    required this.kind,
    required this.number,
    required this.notes,
    this.channel = 0,
  });

  /// The engine MIDI port, `0..kMaxMidiPorts-1`.
  final int port;

  /// The MIDI channel, `1..16`, or `0` for any.
  final int channel;

  /// Whether [number] is a note or a controller.
  final MidiRemapKind kind;

  /// The note or controller number, `0..127`.
  final int number;

  /// The notes to play, `1..kMaxRemapNotes` of them, each `0..127`.
  final List<int> notes;

  /// Whether every field is in the range the engine accepts.
  bool get isValid =>
      _inRange(port, 0, kMaxMidiPorts - 1) &&
      _inRange(channel, 0, 16) &&
      _inRange(number, 0, 127) &&
      notes.isNotEmpty &&
      notes.length <= kMaxRemapNotes &&
      notes.every((n) => _inRange(n, 0, 127));

  @override
  bool operator ==(Object other) =>
      other is InstrumentRemap &&
      other.port == port &&
      other.channel == channel &&
      other.kind == kind &&
      other.number == number &&
      _listEquals(other.notes, notes);

  @override
  int get hashCode =>
      Object.hash(port, channel, kind, number, Object.hashAll(notes));
}

/// Which MIDI one instrument slot plays.
@immutable
class InstrumentRoute {
  /// Creates an [InstrumentRoute].
  const new({
    required this.midiEnabled,
    this.resting = false,
    this.port = 0,
    this.channel = 0,
    this.low = 0,
    this.high = 127,
    this.remaps = const [],
  });

  /// A slot that plays no MIDI.
  static const InstrumentRoute disabled = InstrumentRoute(midiEnabled: false);

  /// Whether the slot plays MIDI at all (ordinary notes and remaps).
  final bool midiEnabled;

  /// Whether the slot starts nothing from MIDI for now while the notes it
  /// already holds go on until they are let go: another instrument has the
  /// keyboard.
  final bool resting;

  /// The engine MIDI port its ordinary notes come from.
  final int port;

  /// The MIDI channel, `1..16`, or `0` for any.
  final int channel;

  /// The lowest note played, `0..127`.
  final int low;

  /// The highest note played, `low..127`.
  final int high;

  /// The slot's remaps, at most [kMaxInstrumentRemaps].
  final List<InstrumentRemap> remaps;

  /// Whether every field is in the range the engine accepts.
  bool get isValid =>
      _inRange(port, 0, kMaxMidiPorts - 1) &&
      _inRange(channel, 0, 16) &&
      _inRange(low, 0, 127) &&
      _inRange(high, low, 127) &&
      remaps.length <= kMaxInstrumentRemaps &&
      remaps.every((r) => r.isValid);

  @override
  bool operator ==(Object other) =>
      other is InstrumentRoute &&
      other.midiEnabled == midiEnabled &&
      other.resting == resting &&
      other.port == port &&
      other.channel == channel &&
      other.low == low &&
      other.high == high &&
      _listEquals(other.remaps, remaps);

  @override
  int get hashCode => Object.hash(
    midiEnabled,
    resting,
    port,
    channel,
    low,
    high,
    Object.hashAll(remaps),
  );
}

/// An open MIDI capture the engine can read directly: the native `le_midi`
/// handle a `MidiClient` owns. Valid until that client is disposed; closing
/// or disposing the client detaches it from the engine first.
@immutable
class MidiCaptureHandle {
  /// Wraps the native capture [pointer].
  const new(this.pointer);

  /// The native `le_midi*`.
  final Pointer<le_midi> pointer;

  @override
  bool operator ==(Object other) =>
      other is MidiCaptureHandle && other.pointer == pointer;

  @override
  int get hashCode => pointer.address.hashCode;
}

/// The engine's instrument state, read from the snapshot.
@immutable
class InstrumentsSnapshot {
  /// Creates an [InstrumentsSnapshot].
  const new({
    required this.patches,
    required this.voices,
    required this.peaks,
    required this.monitorPeaks,
    this.voicesStolen = 0,
    this.voicesStolenHard = 0,
    this.synthEpoch = 0,
    this.eventsRefused = 0,
    this.fallbackBlocks = 0,
    this.sustainRefused = 0,
    this.sustainMask = 0,
  });

  /// Projects the instrument fields of a native snapshot.
  factory fromNative(le_snapshot native) => InstrumentsSnapshot(
    patches: [
      for (var k = 0; k < kMaxInstruments; k++) native.instrument_patch[k],
    ],
    voices: [
      for (var k = 0; k < kMaxInstruments; k++) native.instrument_voices[k],
    ],
    peaks: [
      for (var k = 0; k < kMaxInstruments; k++) native.instrument_peaks[k],
    ],
    monitorPeaks: [
      for (var k = 0; k < kMaxInstruments; k++)
        native.monitor_peaks[kInstrumentSourceBase + k],
    ],
    voicesStolen: native.voices_stolen,
    voicesStolenHard: native.voices_stolen_hard,
    synthEpoch: native.synth_epoch,
    eventsRefused: native.instrument_events_refused,
    fallbackBlocks: native.instrument_fallback_blocks,
    sustainRefused: native.instrument_sustain_refused,
    sustainMask: native.instrument_sustain_mask,
  );

  /// No instruments: every slot empty and silent.
  static const InstrumentsSnapshot initial = InstrumentsSnapshot(
    patches: [-1, -1, -1, -1, -1, -1, -1, -1],
    voices: [0, 0, 0, 0, 0, 0, 0, 0],
    peaks: [0, 0, 0, 0, 0, 0, 0, 0],
    monitorPeaks: [0, 0, 0, 0, 0, 0, 0, 0],
  );

  /// Per slot, the patch index the callback applied, or `-1` for none.
  final List<int> patches;

  /// Per slot, its sounding voices (held, sustained or releasing).
  final List<int> voices;

  /// Per slot, its bus's block peak.
  final List<double> peaks;

  /// Per slot, its live monitor's peak (source `kInstrumentSourceBase + k`),
  /// zero when the monitor is off or muted.
  final List<double> monitorPeaks;

  /// Voices taken for new notes with a fade.
  final int voicesStolen;

  /// Voices taken without a fade (no fade slot free).
  final int voicesStolenHard;

  /// Bumped whenever the synth is re-initialised (configure, reopen): every
  /// slot, voice, sustain and route is gone after a change, so the owner
  /// replays its configuration.
  final int synthEpoch;

  /// Note-ons the engine refused because its event ring was full.
  final int eventsRefused;

  /// Blocks too large for the instrument scratch, rendered silent.
  final int fallbackBlocks;

  /// Sustain contributors refused because an instrument had sixteen.
  final int sustainRefused;

  /// Bit k is set while a sustain contributor holds slot k: a CC64 from its
  /// MIDI device as much as a pedal or control. A kit takes none.
  final int sustainMask;

  /// Whether a sustain contributor holds [slot].
  bool sustained(int slot) => (sustainMask >> slot) & 1 == 1;

  /// The total sounding voices.
  int get totalVoices => voices.fold(0, (a, b) => a + b);

  @override
  bool operator ==(Object other) =>
      other is InstrumentsSnapshot &&
      _listEquals(other.patches, patches) &&
      _listEquals(other.voices, voices) &&
      _listEquals(other.peaks, peaks) &&
      _listEquals(other.monitorPeaks, monitorPeaks) &&
      other.voicesStolen == voicesStolen &&
      other.voicesStolenHard == voicesStolenHard &&
      other.synthEpoch == synthEpoch &&
      other.eventsRefused == eventsRefused &&
      other.fallbackBlocks == fallbackBlocks &&
      other.sustainRefused == sustainRefused &&
      other.sustainMask == sustainMask;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(patches),
    Object.hashAll(voices),
    Object.hashAll(peaks),
    Object.hashAll(monitorPeaks),
    voicesStolen,
    voicesStolenHard,
    synthEpoch,
    eventsRefused,
    fallbackBlocks,
    sustainRefused,
    sustainMask,
  );
}

/// The engine's MIDI input ports, read from the snapshot: what is attached and
/// the running totals of binding edges and losses. The per-message totals
/// (`midi_in_events`, `midi_in_stale`) are deliberately not projected: they
/// tick with every message, a MIDI clock 48 times a second, and would make
/// every snapshot unequal to the last.
@immutable
class MidiInputSnapshot {
  /// Creates a [MidiInputSnapshot].
  const new({
    this.overflows = 0,
    this.lost = 0,
    this.attachedMask = 0,
    this.rebinds = 0,
  });

  /// Projects the MIDI input fields of a native snapshot.
  factory fromNative(le_snapshot native) => MidiInputSnapshot(
    overflows: native.midi_in_overflows,
    lost: native.midi_in_lost,
    attachedMask: native.midi_in_attached_mask,
    rebinds: native.midi_in_rebinds,
  );

  /// Nothing attached, nothing received.
  static const MidiInputSnapshot initial = MidiInputSnapshot();

  /// Places where messages were lost (a full ring or an OS overrun).
  final int overflows;

  /// Captures whose device went away while attached.
  final int lost;

  /// Bit `p` set while a capture is attached to port `p`.
  final int attachedMask;

  /// Binding changes (detach, rebind) the drain observed.
  final int rebinds;

  /// Whether a capture is attached to [port].
  bool isAttached(int port) => (attachedMask >> port) & 1 == 1;

  @override
  bool operator ==(Object other) =>
      other is MidiInputSnapshot &&
      other.overflows == overflows &&
      other.lost == lost &&
      other.attachedMask == attachedMask &&
      other.rebinds == rebinds;

  @override
  int get hashCode => Object.hash(overflows, lost, attachedMask, rebinds);
}

bool _inRange(int v, int lo, int hi) => v >= lo && v <= hi;

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
