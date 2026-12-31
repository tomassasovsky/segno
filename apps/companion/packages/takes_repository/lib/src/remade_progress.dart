import 'package:equatable/equatable.dart';

/// How far a remade sound is on this device. It comes in pieces, each a file of
/// its own that is there only when it is whole.
class RemadeProgress extends Equatable {
  /// Creates a [RemadeProgress].
  const new(this.step, {this.here = 0, this.total = 0});

  /// What it does now, or how it ended.
  final RemadeStep step;

  /// How many pieces are here.
  final int here;

  /// How many there are, or 0 until the console said it.
  final int total;

  @override
  List<Object?> get props => [step, here, total];
}

/// What the fetch of a remade sound does, or how it ended.
enum RemadeStep {
  /// The console has not begun to make it.
  waiting,

  /// Its pieces come.
  coming,

  /// The console records a take. It goes on by itself after it.
  recording,

  /// Every piece is here.
  whole(isLast: true),

  /// The console does not know its pedals, or not any more: send them again.
  unknown(isLast: true),

  /// The console could not make it.
  failed(isLast: true),

  /// The console has no room for it.
  noRoomOnConsole(isLast: true),

  /// This device has no room for the rest.
  noRoomHere(isLast: true),

  /// The console does not answer, or does not have the take any more.
  notConnected(isLast: true);

  new({this.isLast = false});

  /// Whether nothing comes after it. Another fetch goes on from what is here.
  final bool isLast;
}
