part of 'mix_channels_cubit.dart';

/// Everything in the mix that is not a track.
class const MixChannelsState({
  /// The inputs, the backing track, the click and the outputs, in this order.
  final List<MixChannel> channels = const [],
}) extends Equatable {
  /// The channel with [id], or null when the console does not have it.
  MixChannel? find(MixChannelId id) {
    for (final channel in channels) {
      if (channel.id == id) return channel;
    }
    return null;
  }

  @override
  List<Object?> get props => [channels];
}

/// Which one of them: an input or an output by its id.
typedef MixChannelId = ({MixChannelKind kind, int index});

/// What a [MixChannel] is.
enum MixChannelKind {
  input,
  backing,
  click,
  output;

  /// Whether it can be louder than it came.
  bool get hasBoost => switch (this) {
    input || output => false,
    backing || click => true,
  };
}

/// One of them.
class const MixChannel({
  required final MixChannelKind kind,

  /// Its linear gain.
  required final double gain,

  /// The id of an input or an output.
  final int index = 0,

  /// What the player calls an input or an output. Null for the others.
  final String? name,

  /// From -1, left, to 1, right. Null where the mix shows none.
  final double? pan,

  /// Null when it has no mute.
  final bool? isMuted,
}) extends Equatable {
  MixChannelId get id => (kind: kind, index: index);

  /// How much of the console's fader it has: all of it, or up to 0 dB.
  double get _top => kind.hasBoost ? 1 : mixerTravelFor(1);

  /// Where the fader is, 0 to 1.
  double get travel => (mixerTravelFor(gain) / _top).clamp(0, 1);

  /// Where the fader is at 0 dB.
  double get unityTravel => mixerTravelFor(1) / _top;

  /// The gain with the fader at [travel].
  double gainAt(double travel) =>
      // At the top the console takes no hair more than 1.
      mixerGainAt(travel * _top).clamp(0, kind.hasBoost ? mixFaderMaxGain : 1);

  /// The command that sets its gain to [gain].
  Command levelCommand(double gain) => switch (kind) {
    MixChannelKind.input => SetInputLevel(input: index, gain: gain),
    MixChannelKind.backing => SetBackingLevel(gain),
    MixChannelKind.click => SetClickLevel(gain),
    MixChannelKind.output => SetOutputLevel(output: index, gain: gain),
  };

  /// The command that sets its pan to [pan]. Null where the mix shows none.
  Command? panCommand(double pan) => switch (kind) {
    MixChannelKind.input => SetInputPan(input: index, pan: pan),
    MixChannelKind.output => SetOutputPan(output: index, pan: pan),
    MixChannelKind.backing || MixChannelKind.click => null,
  };

  /// The command that mutes it, or brings it in. Null when it has no mute.
  Command? muteCommand({required bool muted}) => switch (kind) {
    MixChannelKind.input => SetInputMute(input: index, muted: muted),
    MixChannelKind.output => SetOutputMute(output: index, muted: muted),
    MixChannelKind.backing || MixChannelKind.click => null,
  };

  @override
  List<Object?> get props => [kind, index, name, gain, pan, isMuted];
}
