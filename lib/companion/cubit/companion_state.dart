part of 'companion_cubit.dart';

/// What the page about phones and tablets shows.
class CompanionPageState extends Equatable {
  /// Creates a [CompanionPageState].
  const new({required this.companion, this.codeTimeLeft, this.arrived});

  /// The server, its code and its devices.
  final CompanionState companion;

  /// How long the code still holds, in whole seconds, or null without one.
  final Duration? codeTimeLeft;

  /// The device that connected last while the page was open, or null when it
  /// left again.
  final CompanionDevice? arrived;

  @override
  List<Object?> get props => [companion, codeTimeLeft, arrived];
}
