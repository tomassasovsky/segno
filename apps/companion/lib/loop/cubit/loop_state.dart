part of 'loop_cubit.dart';

/// How loops record, and the click. Each is null until the console says it.
class const LoopState({
  final RecordingInfo? recording,
  final ClickInfo? click,
  final double? clickPan,
}) extends Equatable {
  @override
  List<Object?> get props => [recording, click, clickPan];
}
