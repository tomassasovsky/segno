part of 'backing_cubit.dart';

/// [BackingCubit]'s state: the player's.
class BackingCubitState extends Equatable {
  /// Creates a [BackingCubitState].
  const new({required this.backing});

  /// The player.
  final BackingState backing;

  @override
  List<Object?> get props => [backing];
}
