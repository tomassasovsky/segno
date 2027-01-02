import 'package:companion_protocol/companion_protocol.dart';

/// What [command] sets, as the console's [value] of its key has it. Null when
/// it sets nothing that a value holds.
Object? settingOf(Command command, StateValue value) =>
    switch ((command, value)) {
      (SetTrackLevel(), TrackInfo(:final gain)) => gain,
      (SetTrackPan(), TrackInfo(:final pan)) => pan,
      (SetTrackMute(), TrackInfo(:final muted)) => muted,
      (SetInputLevel(), InputInfo(:final gain)) => gain,
      (SetInputPan(), InputInfo(:final pan)) => pan,
      (SetInputMute(), InputInfo(:final muted)) => muted,
      (SetInputHeard(), InputInfo(:final heard)) => heard,
      (SetMonitorThrough(:final channel), ListenInfo(:final tracks)) =>
        tracks.elementAtOrNull(channel)?.through,
      (SetTrackSolo(:final channel), ListenInfo(:final tracks)) =>
        tracks.elementAtOrNull(channel)?.solo,
      (SetInputRecords(:final input), TrackInfo(:final inputs)) =>
        inputs.contains(input),
      (SetOutputLevel(), OutputMixInfo(:final gain)) => gain,
      (SetOutputPan(), OutputMixInfo(:final pan)) => pan,
      (SetOutputMute(), OutputMixInfo(:final muted)) => muted,
      (SetOutputMono(), OutputMixInfo(:final mono)) => mono,
      (SetBackingLevel(), BackingInfo(:final gain)) => gain,
      (SetBackingPan(), BackingInfo(:final pan)) => pan,
      (SetClickPan(), ClickPanInfo(:final pan)) => pan,
      (SetFadeTime(channel: null), FadeInfo(:final time)) => time,
      // A track without a time of its own says so, which is a setting too.
      (SetFadeTime(:final channel?), FadeInfo(:final own)) => (own[channel],),
      (SetFadeUnit(), FadeInfo(:final unit)) => unit,
      (SetTrackReversed(:final channel), DirectionsInfo(:final tracks)) =>
        tracks.elementAtOrNull(channel)?.reversed,
      (SetTempo(), TransportInfo(:final bpm)) => bpm,
      (SetSignature(), TransportInfo(:final numerator, :final denominator)) => (
        numerator,
        denominator,
      ),
      (SetClickMode(), ClickInfo(:final mode)) => mode,
      (SetClickLevel(), ClickInfo(:final gain)) => gain,
      (SetRecordTiming(), ClickInfo(:final timing)) => timing,
      (SetTrackTiming(:final channel), RecordingInfo(:final ownTimings)) => (
        ownTimings[channel],
      ),
      (SetTakeStart(), RecordingInfo(:final countIn, :final onSound)) => (
        countIn,
        onSound,
      ),
      (SetSecondPress(), RecordingInfo(:final overdubs)) => overdubs,
      (SetLoopLength(channel: null), RecordingInfo(:final bars)) => bars,
      (SetLoopLength(:final channel?), RecordingInfo(:final ownBars)) => (
        ownBars[channel],
      ),
      (SetLayerFade(channel: null), RecordingInfo(:final fade)) => fade,
      (SetLayerFade(:final channel?), RecordingInfo(:final ownFades)) => (
        ownFades[channel],
      ),
      (SetTrackStart(), PlaybackInfo(:final start)) => start,
      (SetTrackStop(), PlaybackInfo(:final stop)) => stop,
      (SetStopInTracks(), PlaybackInfo(:final stopInTracks)) => stopInTracks,
      (SetPlaysOnce(channel: null), PlaybackInfo(:final once)) => once,
      (SetPlaysOnce(:final channel?), PlaybackInfo(:final ownOnce)) => (
        ownOnce[channel],
      ),
      (SetFollowsTempo(channel: null), PlaybackInfo(:final follows)) => follows,
      (SetFollowsTempo(:final channel?), PlaybackInfo(:final ownFollows)) => (
        ownFollows[channel],
      ),
      (SetPitchMode(channel: null), PlaybackInfo(:final pitch)) => pitch,
      (SetPitchMode(:final channel?), PlaybackInfo(:final ownPitches)) => (
        ownPitches[channel],
      ),
      (SetQuantize(channel: null), PlaybackInfo(:final quantize)) => quantize,
      (SetQuantize(:final channel?), PlaybackInfo(:final ownQuantizes)) => (
        ownQuantizes[channel],
      ),
      (SetLoopMode(), RigInfo(:final mode)) => mode,
      (SetTimingSource(), LoopModesInfo(:final source)) => (source,),
      (SetRhythmTrack(:final channel), LoopModesInfo(:final rhythm)) =>
        rhythm.contains(channel),
      (SetKitSound(:final kit), InstrumentsInfo(:final kits)) => [
        for (final KitInfo(:id, :sound) in kits)
          if (id == kit) sound,
      ].firstOrNull,
      (SetKnob(:final slot, :final index), KnobsInfo(:final pedals)) =>
        pedals[slot]?.values[index]?.setting,
      _ => null,
    };

/// Whether [a] and [b] are the same setting. The console keeps a number its
/// own way, so it can come back a hair away from what was sent.
bool sameSetting(Object? a, Object? b) =>
    a is double && b is double ? (a - b).abs() < 0.001 : a == b;

/// The console's [value] with what a finger sets by [command]: only a control
/// that a finger can hold changes it. Every text stays the console's.
StateValue withSetting(Command command, StateValue value) => switch ((
  command,
  value,
)) {
  (SetTrackLevel(:final gain), final TrackInfo track) => _track(
    track,
    gain: gain,
  ),
  (SetTrackPan(:final pan), final TrackInfo track) => _track(track, pan: pan),
  (SetInputLevel(:final gain), final InputInfo input) => _input(
    input,
    gain: gain,
  ),
  (SetInputPan(:final pan), final InputInfo input) => _input(input, pan: pan),
  (SetOutputLevel(:final gain), final OutputMixInfo output) => _output(
    output,
    gain: gain,
  ),
  (SetOutputPan(:final pan), final OutputMixInfo output) => _output(
    output,
    pan: pan,
  ),
  (SetBackingLevel(:final gain), BackingInfo(:final pan)) => BackingInfo(
    gain: gain,
    pan: pan,
  ),
  (SetBackingPan(:final pan), BackingInfo(:final gain)) => BackingInfo(
    gain: gain,
    pan: pan,
  ),
  (SetClickPan(:final pan), ClickPanInfo()) => ClickPanInfo(pan: pan),
  (final SetFadeTime fade, final FadeInfo info) => _faded(info, fade),
  (SetTempo(:final bpm), final TransportInfo transport) => TransportInfo(
    playing: transport.playing,
    canPlay: transport.canPlay,
    canStop: transport.canStop,
    bpm: bpm,
    loopBpm: transport.loopBpm,
    numerator: transport.numerator,
    denominator: transport.denominator,
    loopBars: transport.loopBars,
    countingIn: transport.countingIn,
    tempoLocked: transport.tempoLocked,
    externalClock: transport.externalClock,
    signatureLocked: transport.signatureLocked,
    canHalve: transport.canHalve,
    canDouble: transport.canDouble,
  ),
  (SetClickLevel(:final gain), ClickInfo(:final mode, :final timing)) =>
    ClickInfo(mode: mode, gain: gain, timing: timing),
  (final SetLayerFade fade, final RecordingInfo info) => _layered(info, fade),
  (final SetQuantize set, final PlaybackInfo info) => _quantized(info, set),
  (final SetKnob knob, KnobsInfo(:final pedals)) => KnobsInfo({
    for (final MapEntry(key: slot, value: pedal) in pedals.entries)
      slot: slot == knob.slot ? _turned(pedal, knob) : pedal,
  }),
  _ => value,
};

TrackInfo _track(TrackInfo track, {double? gain, double? pan}) => TrackInfo(
  name: track.name,
  state: track.state,
  gain: gain ?? track.gain,
  pan: pan ?? track.pan,
  muted: track.muted,
  parked: track.parked,
  inputs: track.inputs,
  locked: track.locked,
  looks: track.looks,
);

InputInfo _input(InputInfo input, {double? gain, double? pan}) => InputInfo(
  name: input.name,
  source: input.source,
  pair: input.pair,
  gain: gain ?? input.gain,
  pan: pan ?? input.pan,
  muted: input.muted,
  heard: input.heard,
  looks: input.looks,
);

OutputMixInfo _output(OutputMixInfo output, {double? gain, double? pan}) =>
    OutputMixInfo(
      gain: gain ?? output.gain,
      pan: pan ?? output.pan,
      muted: output.muted,
      mono: output.mono,
    );

FadeInfo _faded(FadeInfo info, SetFadeTime fade) {
  final SetFadeTime(:channel, :time) = fade;
  // The unit changed under the finger, and the new one has other times.
  if (time != null && !info.unit.has(time)) return info;
  return FadeInfo(
    unit: info.unit,
    time: channel == null ? time ?? info.time : info.time,
    own: {
      for (final MapEntry(key: each, value: own) in info.own.entries)
        if (each != channel) each: own,
      ?channel: ?time,
    },
  );
}

RecordingInfo _layered(RecordingInfo info, SetLayerFade fade) {
  final SetLayerFade(:channel, :percent) = fade;
  return RecordingInfo(
    ownTimings: info.ownTimings,
    countIn: info.countIn,
    onSound: info.onSound,
    overdubs: info.overdubs,
    bars: info.bars,
    ownBars: info.ownBars,
    end: info.end,
    fade: channel == null ? percent ?? info.fade : info.fade,
    ownFades: {
      for (final MapEntry(key: each, value: own) in info.ownFades.entries)
        if (each != channel) each: own,
      ?channel: ?percent,
    },
  );
}

PlaybackInfo _quantized(PlaybackInfo info, SetQuantize set) {
  final SetQuantize(:channel, :quantize) = set;
  if (quantize == null) return info;
  // The finger turns only how far notes move. To which, someone else can choose
  // meanwhile.
  LoopQuantize turned(LoopQuantize said) =>
      LoopQuantize(said.note, amount: quantize.amount);
  return PlaybackInfo(
    start: info.start,
    stop: info.stop,
    stopInTracks: info.stopInTracks,
    once: info.once,
    ownOnce: info.ownOnce,
    follows: info.follows,
    ownFollows: info.ownFollows,
    pitch: info.pitch,
    ownPitches: info.ownPitches,
    quantize: channel == null ? turned(info.quantize) : info.quantize,
    ownQuantizes: {
      for (final MapEntry(key: each, value: own) in info.ownQuantizes.entries)
        if (each != channel) each: own,
      ?channel: turned(info.ownQuantizes[channel] ?? info.quantize),
    },
    missingBeat: info.missingBeat,
  );
}

PedalSettings _turned(PedalSettings pedal, SetKnob knob) => PedalSettings(
  on: pedal.on,
  values: {
    for (final MapEntry(key: index, :value) in pedal.values.entries)
      index: index == knob.index ? KnobValue(knob.setting, value.text) : value,
  },
);
