part of 'footswitch_cubit.dart';

/// The footswitches that can be chosen, and those that are.
class const FootswitchState({
  /// What each is called, by its id. There is none until the console says it.
  final Map<String, String> switches = const {},

  /// The ids of those that turn it. A whole track can have another beside its
  /// own.
  final Set<String> turning = const {},

  /// Whether none can be chosen.
  final bool canBeNone = true,
}) extends Equatable {
  @override
  List<Object?> get props => [switches, turning, canBeNone];
}
