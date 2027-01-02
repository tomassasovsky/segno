import 'package:audio_values/audio_values.dart';
import 'package:companion_protocol/src/quantize_json.dart';
import 'package:companion_protocol/src/state_value.dart';
import 'package:companion_protocol/src/wire.dart';

/// Something the player did on the app, for the console to do.
///
/// Every value is absolute, so a command that is late or comes twice does no
/// harm. A value out of range is a command all the same: the console answers
/// it with `invalid`.
sealed class Command extends WireValue {
  /// Creates a [Command].
  const new();

  /// Reads a [Command]. One this side does not know is an [UnknownCommand],
  /// so that the console can answer it.
  factory fromJson(Map<String, Object?> json) =>
      switch (json.read<String>('kind')) {
        'trackLevel' => SetTrackLevel.fromJson(json),
        'trackPan' => SetTrackPan.fromJson(json),
        'trackMute' => SetTrackMute.fromJson(json),
        'inputLevel' => SetInputLevel.fromJson(json),
        'inputPan' => SetInputPan.fromJson(json),
        'inputMute' => SetInputMute.fromJson(json),
        'inputRecords' => SetInputRecords.fromJson(json),
        'inputHeard' => SetInputHeard.fromJson(json),
        'monitorThrough' => SetMonitorThrough.fromJson(json),
        'trackSolo' => SetTrackSolo.fromJson(json),
        'playsIn' => SetPlaysIn.fromJson(json),
        'outputLevel' => SetOutputLevel.fromJson(json),
        'outputPan' => SetOutputPan.fromJson(json),
        'outputMute' => SetOutputMute.fromJson(json),
        'outputMono' => SetOutputMono.fromJson(json),
        'backingLevel' => SetBackingLevel.fromJson(json),
        'backingPan' => SetBackingPan.fromJson(json),
        'clickPan' => SetClickPan.fromJson(json),
        'spotName' => RenameSpot.fromJson(json),
        'trails' => SetTrails.fromJson(json),
        'fadeTime' => SetFadeTime.fromJson(json),
        'fadeUnit' => SetFadeUnit.fromJson(json),
        'trackReversed' => SetTrackReversed.fromJson(json),
        'footswitch' => SetFootswitch.fromJson(json),
        'tempo' => SetTempo.fromJson(json),
        'signature' => SetSignature.fromJson(json),
        'loopBars' => ScaleLoopBars.fromJson(json),
        'clickMode' => SetClickMode.fromJson(json),
        'clickLevel' => SetClickLevel.fromJson(json),
        'recordTiming' => SetRecordTiming.fromJson(json),
        'trackTiming' => SetTrackTiming.fromJson(json),
        'takeStart' => SetTakeStart.fromJson(json),
        'secondPress' => SetSecondPress.fromJson(json),
        'loopLength' => SetLoopLength.fromJson(json),
        'layerFade' => SetLayerFade.fromJson(json),
        'trackStart' => SetTrackStart.fromJson(json),
        'trackStop' => SetTrackStop.fromJson(json),
        'stopInTracks' => SetStopInTracks.fromJson(json),
        'playsOnce' => SetPlaysOnce.fromJson(json),
        'followsTempo' => SetFollowsTempo.fromJson(json),
        'pitchMode' => SetPitchMode.fromJson(json),
        'quantize' => SetQuantize.fromJson(json),
        'loopMode' => SetLoopMode.fromJson(json),
        'timingSource' => SetTimingSource.fromJson(json),
        'rhythmTrack' => SetRhythmTrack.fromJson(json),
        'play' => const Play(),
        'stop' => const Stop(),
        'hit' => HitPad.fromJson(json),
        'kitAdd' => AddKit.fromJson(json),
        'kitSound' => SetKitSound.fromJson(json),
        'pedalOn' => SetPedalOn.fromJson(json),
        'knob' => SetKnob.fromJson(json),
        'pedalAdd' => AddPedal.fromJson(json),
        'pedalRemove' => RemovePedal.fromJson(json),
        'pedalMove' => MovePedal.fromJson(json),
        'pedalSwap' => SwapPedal.fromJson(json),
        'pedalCopy' => CopyPedal.fromJson(json),
        'pedalReset' => ResetPedal.fromJson(json),
        'pedalOnBeat' => SetPedalOnBeat.fromJson(json),
        'soundLoad' => LoadSound.fromJson(json),
        'soundSave' => SaveSound.fromJson(json),
        'soundRename' => RenameSound.fromJson(json),
        'soundDelete' => DeleteSound.fromJson(json),
        'effectsOn' => SetEffectsOn.fromJson(json),
        'undoEdit' => UndoEdit.fromJson(json),
        'sessionOpen' => OpenSession.fromJson(json),
        final kind => UnknownCommand(kind),
      };

  /// Its name on the wire.
  String get kind;

  /// What it turns: two commands with the same one set the same thing, and
  /// the later one wins.
  Object get control => kind;

  @override
  Map<String, Object?> toJson() => {'kind': kind};

  @override
  List<Object?> get props => const [];
}

/// Sets the level of a track.
final class SetTrackLevel extends Command {
  /// Creates a [SetTrackLevel].
  const new({required this.channel, required this.gain});

  /// Reads a [SetTrackLevel].
  factory fromJson(Map<String, Object?> json) =>
      SetTrackLevel(channel: json.read('ch'), gain: json.readDouble('gain'));

  /// The track, from 0.
  final int channel;

  /// Its linear gain, 0 to 2.
  final double gain;

  @override
  String get kind => 'trackLevel';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'gain': gain,
  };

  @override
  List<Object?> get props => [channel, gain];
}

/// Sets the pan of a track.
final class SetTrackPan extends Command {
  /// Creates a [SetTrackPan].
  const new({required this.channel, required this.pan});

  /// Reads a [SetTrackPan].
  factory fromJson(Map<String, Object?> json) =>
      SetTrackPan(channel: json.read('ch'), pan: json.readDouble('pan'));

  /// The track, from 0.
  final int channel;

  /// -1 to 1.
  final double pan;

  @override
  String get kind => 'trackPan';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'pan': pan,
  };

  @override
  List<Object?> get props => [channel, pan];
}

/// Silences a track or lets it be heard.
final class SetTrackMute extends Command {
  /// Creates a [SetTrackMute].
  const new({required this.channel, required this.muted});

  /// Reads a [SetTrackMute].
  factory fromJson(Map<String, Object?> json) =>
      SetTrackMute(channel: json.read('ch'), muted: json.read('muted'));

  /// The track, from 0.
  final int channel;

  /// Whether it is silent.
  final bool muted;

  @override
  String get kind => 'trackMute';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'muted': muted,
  };

  @override
  List<Object?> get props => [channel, muted];
}

/// Sets how loud an input is heard. A kit is one too.
final class SetInputLevel extends Command {
  /// Creates a [SetInputLevel].
  const new({required this.input, required this.gain});

  /// Reads a [SetInputLevel].
  factory fromJson(Map<String, Object?> json) =>
      SetInputLevel(input: json.read('input'), gain: json.readDouble('gain'));

  /// The input, by its id.
  final int input;

  /// Its linear gain, 0 to 1.
  final double gain;

  @override
  String get kind => 'inputLevel';

  @override
  Object get control => (kind, input);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'input': input,
    'gain': gain,
  };

  @override
  List<Object?> get props => [input, gain];
}

/// Sets the pan of an input, or the balance of a pair.
final class SetInputPan extends Command {
  /// Creates a [SetInputPan].
  const new({required this.input, required this.pan});

  /// Reads a [SetInputPan].
  factory fromJson(Map<String, Object?> json) =>
      SetInputPan(input: json.read('input'), pan: json.readDouble('pan'));

  /// The input, by its id.
  final int input;

  /// -1 to 1.
  final double pan;

  @override
  String get kind => 'inputPan';

  @override
  Object get control => (kind, input);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'input': input,
    'pan': pan,
  };

  @override
  List<Object?> get props => [input, pan];
}

/// Silences the live sound of an input.
final class SetInputMute extends Command {
  /// Creates a [SetInputMute].
  const new({required this.input, required this.muted});

  /// Reads a [SetInputMute].
  factory fromJson(Map<String, Object?> json) =>
      SetInputMute(input: json.read('input'), muted: json.read('muted'));

  /// The input, by its id.
  final int input;

  /// Whether it is silent.
  final bool muted;

  @override
  String get kind => 'inputMute';

  @override
  Object get control => (kind, input);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'input': input,
    'muted': muted,
  };

  @override
  List<Object?> get props => [input, muted];
}

/// Sets when an input is heard while it is played.
final class SetInputHeard extends Command {
  /// Creates a [SetInputHeard].
  const new({required this.input, required this.heard});

  /// Reads a [SetInputHeard].
  factory fromJson(Map<String, Object?> json) => SetInputHeard(
    input: json.read('input'),
    heard: json.readEnum('heard', InputHeard.values),
  );

  /// The input, by its id.
  final int input;

  /// When it is heard.
  final InputHeard heard;

  @override
  String get kind => 'inputHeard';

  @override
  Object get control => (kind, input);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'input': input,
    'heard': heard.name,
  };

  @override
  List<Object?> get props => [input, heard];
}

/// Sets when a track's pedals are heard on the inputs it records.
final class SetMonitorThrough extends Command {
  /// Creates a [SetMonitorThrough].
  const new({required this.channel, required this.mode});

  /// Reads a [SetMonitorThrough].
  factory fromJson(Map<String, Object?> json) => SetMonitorThrough(
    channel: json.read('ch'),
    mode: json.readEnum('mode', MonitorThrough.values),
  );

  /// The track, from 0.
  final int channel;

  /// When they are heard.
  final MonitorThrough mode;

  @override
  String get kind => 'monitorThrough';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'mode': mode.name,
  };

  @override
  List<Object?> get props => [channel, mode];
}

/// Lets only the tracks that play alone be heard, or ends that for a track.
final class SetTrackSolo extends Command {
  /// Creates a [SetTrackSolo].
  const new({required this.channel, required this.solo});

  /// Reads a [SetTrackSolo].
  factory fromJson(Map<String, Object?> json) =>
      SetTrackSolo(channel: json.read('ch'), solo: json.read('solo'));

  /// The track, from 0.
  final int channel;

  /// Whether it plays alone, with the others that do.
  final bool solo;

  @override
  String get kind => 'trackSolo';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'solo': solo,
  };

  @override
  List<Object?> get props => [channel, solo];
}

/// Sets whether an input records to a track.
final class SetInputRecords extends Command {
  /// Creates a [SetInputRecords].
  const new({required this.input, required this.channel, required this.on});

  /// Reads a [SetInputRecords].
  factory fromJson(Map<String, Object?> json) => SetInputRecords(
    input: json.read('input'),
    channel: json.read('ch'),
    on: json.read('on'),
  );

  /// The input, by its id.
  final int input;

  /// The track, from 0.
  final int channel;

  /// Whether it records there.
  final bool on;

  @override
  String get kind => 'inputRecords';

  @override
  Object get control => (kind, input, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'input': input,
    'ch': channel,
    'on': on,
  };

  @override
  List<Object?> get props => [input, channel, on];
}

/// Sets whether a source plays in an output.
final class SetPlaysIn extends Command {
  /// Creates a [SetPlaysIn].
  const new({required this.source, required this.output, required this.on});

  /// Reads a [SetPlaysIn].
  factory fromJson(Map<String, Object?> json) => SetPlaysIn(
    source: json.read('source'),
    output: json.read('output'),
    on: json.read('on'),
  );

  /// The source, a `PlaySource.text`.
  final String source;

  /// The output, an `OutputInfo.id`.
  final int output;

  /// Whether it plays there.
  final bool on;

  @override
  String get kind => 'playsIn';

  @override
  Object get control => (kind, source, output);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'source': source,
    'output': output,
    'on': on,
  };

  @override
  List<Object?> get props => [source, output, on];
}

/// Sets how loud an output is.
final class SetOutputLevel extends Command {
  /// Creates a [SetOutputLevel].
  const new({required this.output, required this.gain});

  /// Reads a [SetOutputLevel].
  factory fromJson(Map<String, Object?> json) => SetOutputLevel(
    output: json.read('output'),
    gain: json.readDouble('gain'),
  );

  /// The output, an `OutputInfo.id`.
  final int output;

  /// Its linear gain, 0 to 1.
  final double gain;

  @override
  String get kind => 'outputLevel';

  @override
  Object get control => (kind, output);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'output': output,
    'gain': gain,
  };

  @override
  List<Object?> get props => [output, gain];
}

/// Sets the balance between the jacks of an output.
final class SetOutputPan extends Command {
  /// Creates a [SetOutputPan].
  const new({required this.output, required this.pan});

  /// Reads a [SetOutputPan].
  factory fromJson(Map<String, Object?> json) =>
      SetOutputPan(output: json.read('output'), pan: json.readDouble('pan'));

  /// The output, an `OutputInfo.id`.
  final int output;

  /// -1 to 1.
  final double pan;

  @override
  String get kind => 'outputPan';

  @override
  Object get control => (kind, output);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'output': output,
    'pan': pan,
  };

  @override
  List<Object?> get props => [output, pan];
}

/// Silences an output or lets it be heard.
final class SetOutputMute extends Command {
  /// Creates a [SetOutputMute].
  const new({required this.output, required this.muted});

  /// Reads a [SetOutputMute].
  factory fromJson(Map<String, Object?> json) =>
      SetOutputMute(output: json.read('output'), muted: json.read('muted'));

  /// The output, an `OutputInfo.id`.
  final int output;

  /// Whether it is silent.
  final bool muted;

  @override
  String get kind => 'outputMute';

  @override
  Object get control => (kind, output);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'output': output,
    'muted': muted,
  };

  @override
  List<Object?> get props => [output, muted];
}

/// Sets whether both jacks of an output play the same.
final class SetOutputMono extends Command {
  /// Creates a [SetOutputMono].
  const new({required this.output, required this.mono});

  /// Reads a [SetOutputMono].
  factory fromJson(Map<String, Object?> json) =>
      SetOutputMono(output: json.read('output'), mono: json.read('mono'));

  /// The output, an `OutputInfo.id`.
  final int output;

  /// Whether they do.
  final bool mono;

  @override
  String get kind => 'outputMono';

  @override
  Object get control => (kind, output);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'output': output,
    'mono': mono,
  };

  @override
  List<Object?> get props => [output, mono];
}

/// Sets how loud the backing track is.
final class SetBackingLevel extends Command {
  /// Creates a [SetBackingLevel].
  const new(this.gain);

  /// Reads a [SetBackingLevel].
  factory fromJson(Map<String, Object?> json) =>
      SetBackingLevel(json.readDouble('gain'));

  /// Its linear gain, 0 to 2.
  final double gain;

  @override
  String get kind => 'backingLevel';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'gain': gain};

  @override
  List<Object?> get props => [gain];
}

/// Sets the balance of the backing track.
final class SetBackingPan extends Command {
  /// Creates a [SetBackingPan].
  const new(this.pan);

  /// Reads a [SetBackingPan].
  factory fromJson(Map<String, Object?> json) =>
      SetBackingPan(json.readDouble('pan'));

  /// -1 to 1.
  final double pan;

  @override
  String get kind => 'backingPan';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'pan': pan};

  @override
  List<Object?> get props => [pan];
}

/// Sets where the click is between left and right.
final class SetClickPan extends Command {
  /// Creates a [SetClickPan].
  const new(this.pan);

  /// Reads a [SetClickPan].
  factory fromJson(Map<String, Object?> json) =>
      SetClickPan(json.readDouble('pan'));

  /// -1 to 1.
  final double pan;

  @override
  String get kind => 'clickPan';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'pan': pan};

  @override
  List<Object?> get props => [pan];
}

/// Sets what an input, a track or an output is called.
final class RenameSpot extends Command {
  /// Creates a [RenameSpot].
  const new({required this.spot, required this.name});

  /// Reads a [RenameSpot].
  factory fromJson(Map<String, Object?> json) =>
      RenameSpot(spot: json.read('spot'), name: json.read('name'));

  /// Which one, a `BoardPlace.text`.
  final String spot;

  /// What it is called from now on. An input or an output without a name is
  /// called by its jack.
  final String name;

  @override
  String get kind => 'spotName';

  @override
  Object get control => (kind, spot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'spot': spot,
    'name': name,
  };

  @override
  List<Object?> get props => [spot, name];
}

/// Sets whether the echoes of a board's pedals ring out after Stop.
final class SetTrails extends Command {
  /// Creates a [SetTrails].
  const new({required this.spot, required this.on});

  /// Reads a [SetTrails].
  factory fromJson(Map<String, Object?> json) =>
      SetTrails(spot: json.read('spot'), on: json.read('on'));

  /// The board of an input or a track, a `BoardPlace.text`.
  final String spot;

  /// Whether they do.
  final bool on;

  @override
  String get kind => 'trails';

  @override
  Object get control => (kind, spot);

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'spot': spot, 'on': on};

  @override
  List<Object?> get props => [spot, on];
}

/// Sets how long Fade takes.
final class SetFadeTime extends Command {
  /// Creates a [SetFadeTime].
  const new({required this.time, this.channel});

  /// Reads a [SetFadeTime].
  factory fromJson(Map<String, Object?> json) => SetFadeTime(
    channel: json.readOrNull('ch'),
    time: json.readDoubleOrNull('time'),
  );

  /// The track, from 0, or null for every track without a time of its own.
  final int? channel;

  /// The time, in the `FadeUnit` in use. Null takes a track's own away.
  final double? time;

  @override
  String get kind => 'fadeTime';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'time': ?time,
  };

  @override
  List<Object?> get props => [channel, time];
}

/// Sets what every Fade time counts in.
final class SetFadeUnit extends Command {
  /// Creates a [SetFadeUnit].
  const new(this.unit);

  /// Reads a [SetFadeUnit].
  factory fromJson(Map<String, Object?> json) =>
      SetFadeUnit(json.readEnum('unit', FadeUnit.values));

  /// The unit.
  final FadeUnit unit;

  @override
  String get kind => 'fadeUnit';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'unit': unit.name};

  @override
  List<Object?> get props => [unit];
}

/// Sets which way a track plays.
final class SetTrackReversed extends Command {
  /// Creates a [SetTrackReversed].
  const new({required this.channel, required this.reversed});

  /// Reads a [SetTrackReversed].
  factory fromJson(Map<String, Object?> json) => SetTrackReversed(
    channel: json.read('ch'),
    reversed: json.read('reversed'),
  );

  /// The track, from 0.
  final int channel;

  /// Whether it plays backwards.
  final bool reversed;

  @override
  String get kind => 'trackReversed';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'reversed': reversed,
  };

  @override
  List<Object?> get props => [channel, reversed];
}

/// Has one footswitch turn a pedal, or a whole board, on and off in FX mode.
final class SetFootswitch extends Command {
  /// Creates a [SetFootswitch].
  const new({required this.chain, required this.to, this.slot});

  /// Reads a [SetFootswitch].
  factory fromJson(Map<String, Object?> json) => SetFootswitch(
    chain: json.read('chain'),
    slot: json.readOrNull('slot'),
    to: json.readOrNull('to'),
  );

  /// The chain that the pedal is in, a `BoardPlace.text`, or the whole board.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`, or null for the whole board.
  final String? slot;

  /// The footswitch, by its `FootswitchInfo.id`, or null for none.
  final String? to;

  @override
  String get kind => 'footswitch';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': ?slot,
    'to': ?to,
  };

  @override
  List<Object?> get props => [chain, slot, to];
}

/// Sets the tempo, or clears it.
final class SetTempo extends Command {
  /// Creates a [SetTempo].
  const new(this.bpm);

  /// Reads a [SetTempo].
  factory fromJson(Map<String, Object?> json) =>
      SetTempo(json.readDouble('bpm'));

  /// 30 to 300, or 0 for none.
  final double bpm;

  @override
  String get kind => 'tempo';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'bpm': bpm};

  @override
  List<Object?> get props => [bpm];
}

/// Sets the time signature.
final class SetSignature extends Command {
  /// Creates a [SetSignature].
  const new({required this.numerator, required this.denominator});

  /// Reads a [SetSignature].
  factory fromJson(Map<String, Object?> json) =>
      SetSignature(numerator: json.read('num'), denominator: json.read('den'));

  /// The beats in a bar.
  final int numerator;

  /// The note that a beat is.
  final int denominator;

  @override
  String get kind => 'signature';

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'num': numerator,
    'den': denominator,
  };

  @override
  List<Object?> get props => [numerator, denominator];
}

/// Reads the loop as twice its bars, or as half of them. The tempo goes along
/// with them, and the loop sounds the same.
final class ScaleLoopBars extends Command {
  /// Creates a [ScaleLoopBars].
  const new({required this.twice});

  /// Reads a [ScaleLoopBars].
  factory fromJson(Map<String, Object?> json) =>
      ScaleLoopBars(twice: json.read('twice'));

  /// Whether it is twice the bars, and not half of them.
  final bool twice;

  @override
  String get kind => 'loopBars';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'twice': twice};

  @override
  List<Object?> get props => [twice];
}

/// Sets when the click is heard.
final class SetClickMode extends Command {
  /// Creates a [SetClickMode].
  const new(this.mode);

  /// Reads a [SetClickMode].
  factory fromJson(Map<String, Object?> json) =>
      SetClickMode(json.readEnum('mode', ClickMode.values));

  /// When.
  final ClickMode mode;

  @override
  String get kind => 'clickMode';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'mode': mode.name};

  @override
  List<Object?> get props => [mode];
}

/// Sets the level of the click.
final class SetClickLevel extends Command {
  /// Creates a [SetClickLevel].
  const new(this.gain);

  /// Reads a [SetClickLevel].
  factory fromJson(Map<String, Object?> json) =>
      SetClickLevel(json.readDouble('gain'));

  /// Its linear gain, 0 to 2.
  final double gain;

  @override
  String get kind => 'clickLevel';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'gain': gain};

  @override
  List<Object?> get props => [gain];
}

/// Sets when a record press over a loop takes effect.
final class SetRecordTiming extends Command {
  /// Creates a [SetRecordTiming].
  const new(this.timing);

  /// Reads a [SetRecordTiming].
  factory fromJson(Map<String, Object?> json) =>
      SetRecordTiming(json.readEnum('timing', RecordTiming.values));

  /// When.
  final RecordTiming timing;

  @override
  String get kind => 'recordTiming';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'timing': timing.name};

  @override
  List<Object?> get props => [timing];
}

/// Sets when a take starts on one track.
final class SetTrackTiming extends Command {
  /// Creates a [SetTrackTiming].
  const new({required this.channel, required this.timing});

  /// Reads a [SetTrackTiming].
  factory fromJson(Map<String, Object?> json) => SetTrackTiming(
    channel: json.read('ch'),
    timing: json.readEnumOrNull('timing', RecordTiming.values),
  );

  /// The track, from 0.
  final int channel;

  /// The timing. Null takes the track's own away.
  final RecordTiming? timing;

  @override
  String get kind => 'trackTiming';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'timing': ?timing?.name,
  };

  @override
  List<Object?> get props => [channel, timing];
}

/// Sets what comes before a recording: bars that are counted, the first sound,
/// or neither. Never both.
final class SetTakeStart extends Command {
  /// Creates a [SetTakeStart].
  const new({required this.countIn, required this.onSound});

  /// Reads a [SetTakeStart].
  factory fromJson(Map<String, Object?> json) => SetTakeStart(
    countIn: json.read('countIn'),
    onSound: json.read('onSound'),
  );

  /// The bars: 0, 1, 2 or 4.
  final int countIn;

  /// Whether it starts on the first sound.
  final bool onSound;

  @override
  String get kind => 'takeStart';

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'countIn': countIn,
    'onSound': onSound,
  };

  @override
  List<Object?> get props => [countIn, onSound];
}

/// Sets what the press that ends a first loop does.
final class SetSecondPress extends Command {
  /// Creates a [SetSecondPress].
  const new({required this.overdubs});

  /// Reads a [SetSecondPress].
  factory fromJson(Map<String, Object?> json) =>
      SetSecondPress(overdubs: json.read('overdubs'));

  /// Whether it goes on to overdub, or plays the loop.
  final bool overdubs;

  @override
  String get kind => 'secondPress';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'overdubs': overdubs};

  @override
  List<Object?> get props => [overdubs];
}

/// Sets how long a first loop is.
final class SetLoopLength extends Command {
  /// Creates a [SetLoopLength].
  const new({required this.bars, this.channel});

  /// Reads a [SetLoopLength].
  factory fromJson(Map<String, Object?> json) => SetLoopLength(
    channel: json.readOrNull('ch'),
    bars: json.readOrNull('bars'),
  );

  /// The track, from 0, or null for every track without a length of its own.
  final int? channel;

  /// 1 to 64, or 0 for as long as it is played. Null takes a track's own away.
  final int? bars;

  @override
  String get kind => 'loopLength';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'bars': ?bars,
  };

  @override
  List<Object?> get props => [channel, bars];
}

/// Sets how much older layers fade with each overdub.
final class SetLayerFade extends Command {
  /// Creates a [SetLayerFade].
  const new({required this.percent, this.channel});

  /// Reads a [SetLayerFade].
  factory fromJson(Map<String, Object?> json) => SetLayerFade(
    channel: json.readOrNull('ch'),
    percent: json.readOrNull('percent'),
  );

  /// The track, from 0, or null for every track without a setting of its own.
  final int? channel;

  /// 0, which keeps them all, to 100. Null takes a track's own away.
  final int? percent;

  @override
  String get kind => 'layerFade';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'percent': ?percent,
  };

  @override
  List<Object?> get props => [channel, percent];
}

/// Sets how a stopped track starts again.
final class SetTrackStart extends Command {
  /// Creates a [SetTrackStart].
  const new(this.start);

  /// Reads a [SetTrackStart].
  factory fromJson(Map<String, Object?> json) =>
      SetTrackStart(json.readEnum('start', TrackStart.values));

  /// How it starts.
  final TrackStart start;

  @override
  String get kind => 'trackStart';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'start': start.name};

  @override
  List<Object?> get props => [start];
}

/// Sets when a track that is stopped falls silent.
final class SetTrackStop extends Command {
  /// Creates a [SetTrackStop].
  const new(this.stop);

  /// Reads a [SetTrackStop].
  factory fromJson(Map<String, Object?> json) =>
      SetTrackStop(json.readEnum('stop', TrackStop.values));

  /// When it does.
  final TrackStop stop;

  @override
  String get kind => 'trackStop';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'stop': stop.name};

  @override
  List<Object?> get props => [stop];
}

/// Sets what STOP does to the selected track in Tracks mode.
final class SetStopInTracks extends Command {
  /// Creates a [SetStopInTracks].
  const new(this.stop);

  /// Reads a [SetStopInTracks].
  factory fromJson(Map<String, Object?> json) =>
      SetStopInTracks(json.readEnum('stop', StopInTracks.values));

  /// What it does.
  final StopInTracks stop;

  @override
  String get kind => 'stopInTracks';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'stop': stop.name};

  @override
  List<Object?> get props => [stop];
}

/// Sets whether loops play once.
final class SetPlaysOnce extends Command {
  /// Creates a [SetPlaysOnce].
  const new({required this.once, this.channel});

  /// Reads a [SetPlaysOnce].
  factory fromJson(Map<String, Object?> json) => SetPlaysOnce(
    channel: json.readOrNull('ch'),
    once: json.readOrNull('once'),
  );

  /// The track, from 0, or null for every track without a setting of its own.
  final int? channel;

  /// Whether they stop at their end, or play again and again. Null takes a
  /// track's own away.
  final bool? once;

  @override
  String get kind => 'playsOnce';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'once': ?once,
  };

  @override
  List<Object?> get props => [channel, once];
}

/// Sets what loops do when the tempo changes.
final class SetFollowsTempo extends Command {
  /// Creates a [SetFollowsTempo].
  const new({required this.follows, this.channel});

  /// Reads a [SetFollowsTempo].
  factory fromJson(Map<String, Object?> json) => SetFollowsTempo(
    channel: json.readOrNull('ch'),
    follows: json.readOrNull('follows'),
  );

  /// The track, from 0, or null for every track without a setting of its own.
  final int? channel;

  /// Whether they follow it, or keep their speed. Null takes a track's own
  /// away.
  final bool? follows;

  @override
  String get kind => 'followsTempo';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'follows': ?follows,
  };

  @override
  List<Object?> get props => [channel, follows];
}

/// Sets what the pitch of a loop does that follows the tempo.
final class SetPitchMode extends Command {
  /// Creates a [SetPitchMode].
  const new({required this.pitch, this.channel});

  /// Reads a [SetPitchMode].
  factory fromJson(Map<String, Object?> json) => SetPitchMode(
    channel: json.readOrNull('ch'),
    pitch: json.readEnumOrNull('pitch', PitchMode.values),
  );

  /// The track, from 0, or null for every track without a setting of its own.
  final int? channel;

  /// What it does. Null takes a track's own away.
  final PitchMode? pitch;

  @override
  String get kind => 'pitchMode';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'pitch': ?pitch?.name,
  };

  @override
  List<Object?> get props => [channel, pitch];
}

/// Sets where the notes of recorded loops move to, and how far.
final class SetQuantize extends Command {
  /// Creates a [SetQuantize].
  const new({required this.quantize, this.channel});

  /// Reads a [SetQuantize].
  factory fromJson(Map<String, Object?> json) => SetQuantize(
    channel: json.readOrNull('ch'),
    quantize: switch (json.readOrNull<Map<String, Object?>>('quantize')) {
      final quantize? => quantizeFromJson(quantize),
      null => null,
    },
  );

  /// The track, from 0, or null for every track without a setting of its own.
  final int? channel;

  /// The notes and how far, in percent. Null takes a track's own away.
  final LoopQuantize? quantize;

  @override
  String get kind => 'quantize';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': ?channel,
    'quantize': ?switch (quantize) {
      final quantize? => quantizeToJson(quantize),
      null => null,
    },
  };

  @override
  List<Object?> get props => [channel, quantize];
}

/// Switches to another loop mode. It is refused when it would do more than the
/// player was told of.
final class SetLoopMode extends Command {
  /// Creates a [SetLoopMode].
  const new(this.mode, {this.agreed = const ModeSwitch()});

  /// Reads a [SetLoopMode].
  factory fromJson(Map<String, Object?> json) => SetLoopMode(
    json.readEnum('mode', LooperMode.values),
    agreed: json.readObject('agreed', ModeSwitch.fromJson),
  );

  /// The mode.
  final LooperMode mode;

  /// What the player agreed to: loops that stop, and tracks that are cleared.
  final ModeSwitch agreed;

  @override
  String get kind => 'loopMode';

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'mode': mode.name,
    'agreed': agreed.toJson(),
  };

  @override
  List<Object?> get props => [mode, agreed];
}

/// Sets the track that the others take their timing from in Sync and Band.
final class SetTimingSource extends Command {
  /// Creates a [SetTimingSource].
  const new(this.channel, {this.stops = false});

  /// Reads a [SetTimingSource].
  factory fromJson(Map<String, Object?> json) =>
      SetTimingSource(json.read('ch'), stops: json.read('stops'));

  /// The track, from 0.
  final int channel;

  /// Whether the player agreed that loops stop for it.
  final bool stops;

  @override
  String get kind => 'timingSource';

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'stops': stops,
  };

  @override
  List<Object?> get props => [channel, stops];
}

/// Lets a track always play in Band, or take turns with the others.
final class SetRhythmTrack extends Command {
  /// Creates a [SetRhythmTrack].
  const new({required this.channel, required this.rhythm});

  /// Reads a [SetRhythmTrack].
  factory fromJson(Map<String, Object?> json) =>
      SetRhythmTrack(channel: json.read('ch'), rhythm: json.read('rhythm'));

  /// The track, from 0.
  final int channel;

  /// Whether it always plays.
  final bool rhythm;

  @override
  String get kind => 'rhythmTrack';

  @override
  Object get control => (kind, channel);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'ch': channel,
    'rhythm': rhythm,
  };

  @override
  List<Object?> get props => [channel, rhythm];
}

/// Starts what Stop stopped. It changes nothing while music plays.
final class Play extends Command {
  /// Creates a [Play].
  const new();

  @override
  String get kind => 'play';

  @override
  Object get control => 'transport';
}

/// Stops every track.
final class Stop extends Command {
  /// Creates a [Stop].
  const new();

  @override
  String get kind => 'stop';

  @override
  Object get control => 'transport';
}

/// Hits a pad.
final class HitPad extends Command {
  /// Creates a [HitPad].
  const new({required this.kit, required this.note, required this.velocity});

  /// Reads a [HitPad].
  factory fromJson(Map<String, Object?> json) => HitPad(
    kit: json.read('kit'),
    note: json.read('note'),
    velocity: json.read('velocity'),
  );

  /// The kit, by its id.
  final String kit;

  /// The pad's `PadInfo.note`.
  final int note;

  /// How hard, 1 to 127.
  final int velocity;

  @override
  String get kind => 'hit';

  @override
  Object get control => (kind, kit, note);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'kit': kit,
    'note': note,
    'velocity': velocity,
  };

  @override
  List<Object?> get props => [kit, note, velocity];
}

/// Adds a drum kit.
final class AddKit extends Command {
  /// Creates an [AddKit].
  const new(this.sound);

  /// Reads an [AddKit].
  factory fromJson(Map<String, Object?> json) => AddKit(json.read('sound'));

  /// The id of its sound.
  final String sound;

  @override
  String get kind => 'kitAdd';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'sound': sound};

  @override
  List<Object?> get props => [sound];
}

/// Gives a kit another sound.
final class SetKitSound extends Command {
  /// Creates a [SetKitSound].
  const new({required this.kit, required this.sound});

  /// Reads a [SetKitSound].
  factory fromJson(Map<String, Object?> json) =>
      SetKitSound(kit: json.read('kit'), sound: json.read('sound'));

  /// The kit, by its id.
  final String kit;

  /// The id of the sound.
  final String sound;

  @override
  String get kind => 'kitSound';

  @override
  Object get control => (kind, kit);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'kit': kit,
    'sound': sound,
  };

  @override
  List<Object?> get props => [kit, sound];
}

/// Switches a pedal.
final class SetPedalOn extends Command {
  /// Creates a [SetPedalOn].
  const new({required this.chain, required this.slot, required this.on});

  /// Reads a [SetPedalOn].
  factory fromJson(Map<String, Object?> json) => SetPedalOn(
    chain: json.read('chain'),
    slot: json.read('slot'),
    on: json.read('on'),
  );

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  /// Whether it is heard.
  final bool on;

  @override
  String get kind => 'pedalOn';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
    'on': on,
  };

  @override
  List<Object?> get props => [chain, slot, on];
}

/// Turns a control of a pedal.
final class SetKnob extends Command {
  /// Creates a [SetKnob].
  const new({
    required this.chain,
    required this.slot,
    required this.index,
    required this.setting,
  });

  /// Reads a [SetKnob].
  factory fromJson(Map<String, Object?> json) => SetKnob(
    chain: json.read('chain'),
    slot: json.read('slot'),
    index: json.read('i'),
    setting: json.readDouble('setting'),
  );

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  /// The control, by its `PedalControl.index`.
  final int index;

  /// Where it stands, 0 to 1.
  final double setting;

  @override
  String get kind => 'knob';

  @override
  Object get control => (kind, chain, slot, index);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
    'i': index,
    'setting': setting,
  };

  @override
  List<Object?> get props => [chain, slot, index, setting];
}

/// Adds a pedal.
final class AddPedal extends Command {
  /// Creates an [AddPedal].
  const new({required this.chain, required this.index, required this.look});

  /// Reads an [AddPedal].
  factory fromJson(Map<String, Object?> json) => AddPedal(
    chain: json.read('chain'),
    index: json.read('index'),
    look: json.read('look'),
  );

  /// The chain to add it to, a `BoardPlace.text`.
  final String chain;

  /// Its place in the chain, from 0. Not `at`: on the wire that is the moment
  /// the player acted.
  final int index;

  /// The pedal, by its `PedalChoice.look`.
  final String look;

  @override
  String get kind => 'pedalAdd';

  @override
  Object get control => (kind, chain);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'index': index,
    'look': look,
  };

  @override
  List<Object?> get props => [chain, index, look];
}

/// Removes a pedal.
final class RemovePedal extends Command {
  /// Creates a [RemovePedal].
  const new({required this.chain, required this.slot});

  /// Reads a [RemovePedal].
  factory fromJson(Map<String, Object?> json) =>
      RemovePedal(chain: json.read('chain'), slot: json.read('slot'));

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  @override
  String get kind => 'pedalRemove';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
  };

  @override
  List<Object?> get props => [chain, slot];
}

/// Moves a pedal to another place on its board.
final class MovePedal extends Command {
  /// Creates a [MovePedal].
  const new({
    required this.chain,
    required this.slot,
    required this.to,
    required this.index,
  });

  /// Reads a [MovePedal].
  factory fromJson(Map<String, Object?> json) => MovePedal(
    chain: json.read('chain'),
    slot: json.read('slot'),
    to: json.read('to'),
    index: json.read('index'),
  );

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`. It gets another one in another chain.
  final String slot;

  /// The chain it goes to, a `BoardPlace.text`: [chain], or another one of the
  /// same board.
  final String to;

  /// How many pedals of [to] stand before it once it is there, from 0. The
  /// pedal itself is not counted: in its own chain, the last place is one less
  /// than the pedals there are.
  final int index;

  @override
  String get kind => 'pedalMove';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
    'to': to,
    'index': index,
  };

  @override
  List<Object?> get props => [chain, slot, to, index];
}

/// Puts another pedal in the place of one. Its footswitch turns the new one.
final class SwapPedal extends Command {
  /// Creates a [SwapPedal].
  const new({required this.chain, required this.slot, required this.look});

  /// Reads a [SwapPedal].
  factory fromJson(Map<String, Object?> json) => SwapPedal(
    chain: json.read('chain'),
    slot: json.read('slot'),
    look: json.read('look'),
  );

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  /// The new pedal, by its `PedalChoice.look`.
  final String look;

  @override
  String get kind => 'pedalSwap';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
    'look': look,
  };

  @override
  List<Object?> get props => [chain, slot, look];
}

/// Puts a copy of a pedal, set as it is, at the end of a chain.
final class CopyPedal extends Command {
  /// Creates a [CopyPedal].
  const new({required this.chain, required this.slot, required this.to});

  /// Reads a [CopyPedal].
  factory fromJson(Map<String, Object?> json) => CopyPedal(
    chain: json.read('chain'),
    slot: json.read('slot'),
    to: json.read('to'),
  );

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  /// The chain that gets it, a `BoardPlace.text`, of any board.
  final String to;

  @override
  String get kind => 'pedalCopy';

  @override
  Object get control => (kind, chain, slot, to);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
    'to': to,
  };

  @override
  List<Object?> get props => [chain, slot, to];
}

/// Puts every control of a pedal back to where it comes.
final class ResetPedal extends Command {
  /// Creates a [ResetPedal].
  const new({required this.chain, required this.slot});

  /// Reads a [ResetPedal].
  factory fromJson(Map<String, Object?> json) =>
      ResetPedal(chain: json.read('chain'), slot: json.read('slot'));

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  @override
  String get kind => 'pedalReset';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
  };

  @override
  List<Object?> get props => [chain, slot];
}

/// Has the times of a pedal follow the beat, or run free.
///
/// Only for one whose `PedalSettings.onBeat` is not null.
final class SetPedalOnBeat extends Command {
  /// Creates a [SetPedalOnBeat].
  const new({required this.chain, required this.slot, required this.onBeat});

  /// Reads a [SetPedalOnBeat].
  factory fromJson(Map<String, Object?> json) => SetPedalOnBeat(
    chain: json.read('chain'),
    slot: json.read('slot'),
    onBeat: json.read('onBeat'),
  );

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`.
  final String slot;

  /// Whether they follow the beat.
  final bool onBeat;

  @override
  String get kind => 'pedalOnBeat';

  @override
  Object get control => (kind, chain, slot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'chain': chain,
    'slot': slot,
    'onBeat': onBeat,
  };

  @override
  List<Object?> get props => [chain, slot, onBeat];
}

/// Loads a sound over every pedal of a track or an input.
final class LoadSound extends Command {
  /// Creates a [LoadSound].
  const new({required this.spot, required this.sound});

  /// Reads a [LoadSound].
  factory fromJson(Map<String, Object?> json) =>
      LoadSound(spot: json.read('spot'), sound: json.readOrNull('sound'));

  /// The track or the input, a `BoardPlace.text`.
  final String spot;

  /// The id of the sound, or null for no pedals at all.
  final String? sound;

  @override
  String get kind => 'soundLoad';

  @override
  Object get control => (kind, spot);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'spot': spot,
    'sound': ?sound,
  };

  @override
  List<Object?> get props => [spot, sound];
}

/// Saves what a board plays as a sound of the player's own. It is refused when
/// another sound than [replacing] has the name.
final class SaveSound extends Command {
  /// Creates a [SaveSound].
  const new({required this.spot, required this.name, this.replacing});

  /// Reads a [SaveSound].
  factory fromJson(Map<String, Object?> json) => SaveSound(
    spot: json.read('spot'),
    name: json.read('name'),
    replacing: json.readOrNull('replacing'),
  );

  /// Whose board it is, a `BoardPlace.text`.
  final String spot;

  /// What it is called.
  final String name;

  /// The id of the saved sound with that name that the player agreed to
  /// replace, or null.
  final String? replacing;

  @override
  String get kind => 'soundSave';

  @override
  Object get control => (kind, spot, name);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'spot': spot,
    'name': name,
    'replacing': ?replacing,
  };

  @override
  List<Object?> get props => [spot, name, replacing];
}

/// Renames a sound that the player saved, and the board of [spot] when it has
/// that sound. It is refused when another sound than [replacing] has the name.
final class RenameSound extends Command {
  /// Creates a [RenameSound].
  const new({
    required this.spot,
    required this.sound,
    required this.name,
    this.replacing,
  });

  /// Reads a [RenameSound].
  factory fromJson(Map<String, Object?> json) => RenameSound(
    spot: json.read('spot'),
    sound: json.read('sound'),
    name: json.read('name'),
    replacing: json.readOrNull('replacing'),
  );

  /// The board that shows it, a `BoardPlace.text`.
  final String spot;

  /// The id of the sound.
  final String sound;

  /// What it is called from now on.
  final String name;

  /// The id of the saved sound with that name that the player agreed to
  /// replace, or null.
  final String? replacing;

  @override
  String get kind => 'soundRename';

  @override
  Object get control => (kind, sound);

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'spot': spot,
    'sound': sound,
    'name': name,
    'replacing': ?replacing,
  };

  @override
  List<Object?> get props => [spot, sound, name, replacing];
}

/// Deletes a sound that the player saved. The boards that have it keep their
/// pedals.
final class DeleteSound extends Command {
  /// Creates a [DeleteSound].
  const new(this.sound);

  /// Reads a [DeleteSound].
  factory fromJson(Map<String, Object?> json) =>
      DeleteSound(json.read('sound'));

  /// The id of the sound.
  final String sound;

  @override
  String get kind => 'soundDelete';

  @override
  Object get control => (kind, sound);

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'sound': sound};

  @override
  List<Object?> get props => [sound];
}

/// Switches every pedal of a track or an input.
final class SetEffectsOn extends Command {
  /// Creates a [SetEffectsOn].
  const new({required this.spot, required this.on});

  /// Reads a [SetEffectsOn].
  factory fromJson(Map<String, Object?> json) =>
      SetEffectsOn(spot: json.read('spot'), on: json.read('on'));

  /// The track or the input, a `BoardPlace.text`.
  final String spot;

  /// Whether they are heard.
  final bool on;

  @override
  String get kind => 'effectsOn';

  @override
  Object get control => (kind, spot);

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'spot': spot, 'on': on};

  @override
  List<Object?> get props => [spot, on];
}

/// Takes back a change that no value can put back.
final class UndoEdit extends Command {
  /// Creates an [UndoEdit].
  const new(this.undo);

  /// Reads an [UndoEdit].
  factory fromJson(Map<String, Object?> json) => UndoEdit(json.read('undo'));

  /// The key of its answer.
  final String undo;

  @override
  String get kind => 'undoEdit';

  @override
  Object get control => (kind, undo);

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'undo': undo};

  @override
  List<Object?> get props => [undo];
}

/// Opens a session.
final class OpenSession extends Command {
  /// Creates an [OpenSession].
  const new(this.session, {this.interrupt = false});

  /// Reads an [OpenSession].
  factory fromJson(Map<String, Object?> json) =>
      OpenSession(json.read('session'), interrupt: json.read('interrupt'));

  /// The session, by its id.
  final String session;

  /// Whether the player agreed to end a recording or the music. Without it the
  /// console answers `wouldInterrupt` when that would happen.
  final bool interrupt;

  @override
  String get kind => 'sessionOpen';

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'session': session,
    'interrupt': interrupt,
  };

  @override
  List<Object?> get props => [session, interrupt];
}

/// A command this side does not know, for the console to answer with
/// `unsupported`.
final class UnknownCommand extends Command {
  /// Creates an [UnknownCommand].
  const new(this.kind);

  @override
  final String kind;

  @override
  List<Object?> get props => [kind];
}
