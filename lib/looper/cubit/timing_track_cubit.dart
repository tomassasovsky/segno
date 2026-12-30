import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

/// What using each track for Sync's and Band's timing would do right now.
final class TimingTrackState extends Equatable {
  /// Creates a [TimingTrackState].
  const new({this.gates = const {}, this.refused = 0});

  /// The engine's answer for each recorded track. An empty track has none.
  final Map<int, LooperModeGate> gates;

  /// How many choices the engine turned down. Each one is a new notice.
  final int refused;

  @override
  List<Object?> get props => [gates, refused];
}

/// Measures which recorded tracks can set the timing in Sync and Band, and
/// moves the timing to one of them.
class TimingTrackCubit({required LooperRepository repository})
    extends Cubit<TimingTrackState> {
  /// Measures nothing until [measure].
  this : super(const TimingTrackState());

  final LooperRepository _repository = repository;

  /// Asks the engine about every recorded track of [rig].
  void measure(LooperState rig) {
    if (isClosed) return;
    emit(
      TimingTrackState(
        gates: {
          for (final track in rig.tracks)
            if (track.hasContent)
              track.channel: _repository.timingTrackGate(
                channel: track.channel,
              ),
        },
        refused: state.refused,
      ),
    );
  }

  /// Makes the take on [channel] the shared loop. The playing tracks stop
  /// first and stay stopped, so ask the player while its gate reads playing.
  void use(int channel) {
    final result = _repository.crownPrimary(channel: channel);
    if (isClosed || result.isOk) return;
    emit(TimingTrackState(gates: state.gates, refused: state.refused + 1));
  }
}
