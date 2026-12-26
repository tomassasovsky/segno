part of 'balance_cubit.dart';

/// The tracks of a take and their balance.
class const BalanceState({
  /// The whole take as it was played, or null while its tracks are not here.
  final TakeEdit? take,

  /// The ids of the inputs that were played live, which are the last tracks of
  /// [take], in its order.
  final List<int> inputs = const [],

  /// The picture of each track, 0 to 255, or null until all of them are drawn.
  final List<Uint8List>? pictures,
  final TakeBalance balance = const TakeBalance(),

  /// Whether the files of the take cannot be read.
  final bool isUnreadable = false,
}) extends Equatable {
  /// How loud the track at [track] is, 1 for as loud as it was played.
  double gainOf(int track) {
    final (:channel, :input) = _soundOf(track);
    return balance.tracks[channel] ?? balance.inputs[input] ?? 1;
  }

  ({int? channel, int? input}) _soundOf(int track) {
    final TakeEdit(:tracks) = take!;
    final channel = tracks[track].channel;
    return (
      channel: channel,
      input: channel == null
          ? inputs[track - (tracks.length - inputs.length)]
          : null,
    );
  }

  BalanceState _with({
    TakeEdit? take,
    List<int>? inputs,
    List<Uint8List>? pictures,
    TakeBalance? balance,
    bool? isUnreadable,
  }) => BalanceState(
    take: take ?? this.take,
    inputs: inputs ?? this.inputs,
    pictures: pictures ?? this.pictures,
    balance: balance ?? this.balance,
    isUnreadable: isUnreadable ?? this.isUnreadable,
  );

  @override
  List<Object?> get props => [take, inputs, pictures, balance, isUnreadable];
}
