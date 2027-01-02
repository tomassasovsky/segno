import 'dart:async';
import 'dart:math' as math;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

/// Moves the ends of what is played and sent of a take. There is nothing to
/// move, and the state is null, until the take is on this device.
class TrimCubit extends Cubit<TrimState?> {
  new({required this._takes, required this._takeId}) : super(null) {
    _local = _takes.local.listen(_found);
  }

  final TakesRepository _takes;
  final String _takeId;
  late final StreamSubscription<void> _local;
  bool _isHeld = false;

  void _found(List<LocalTake> local) {
    final take = local.where((take) => take.id == _takeId).firstOrNull;
    final folder = take?.folder;
    if (_isHeld || folder == null || folder.frames == 0) return;
    emit(
      TrimState(
        stretch: take!.trim ?? TakeStretch(from: 0, to: folder.frames),
        frames: folder.frames,
        sampleRate: folder.sampleRate,
      ),
    );
  }

  /// A finger has the start at [place] of the whole take, 0 to 1.
  void turnStart(double place) => _turn((trim) {
    final TakeStretch(:to) = trim.stretch;
    return TakeStretch(
      from: trim._frameAt(place).clamp(0, to - trim._least(to)),
      to: to,
    );
  });

  /// A finger has the end at [place] of the whole take, 0 to 1.
  void turnEnd(double place) => _turn((trim) {
    final TakeStretch(:from) = trim.stretch;
    return TakeStretch(
      from: from,
      to: trim
          ._frameAt(place)
          .clamp(from + trim._least(trim.frames - from), trim.frames),
    );
  });

  void _turn(TakeStretch Function(TrimState trim) move) {
    final trim = state;
    if (trim == null) return;
    _isHeld = true;
    emit(
      TrimState(
        stretch: move(trim),
        frames: trim.frames,
        sampleRate: trim.sampleRate,
      ),
    );
  }

  /// The finger let go: from now on that is the take. It stops when it plays.
  Future<void> release() async {
    final trim = state;
    if (trim == null || !_isHeld) return;
    _isHeld = false;
    await _takes.setTrim(_takeId, trim.stretch);
  }

  @override
  Future<void> close() async {
    await _local.cancel();
    await super.close();
  }
}

/// What is left of a take.
class const TrimState({
  required final TakeStretch stretch,

  /// How long all of it is.
  required final int frames,
  required final int sampleRate,
}) extends Equatable {
  /// Where it begins and ends in the whole take, 0 to 1.
  double get from => stretch.from / frames;
  double get to => stretch.to / frames;

  /// The time at [place] of the whole take.
  Duration timeAt(double place) => Duration(
    microseconds:
        _frameAt(place) * Duration.microsecondsPerSecond ~/ sampleRate,
  );

  int _frameAt(double place) => (place * frames).round();

  /// A second is the least to leave, or all of the [room] when it is less.
  int _least(int room) => math.min(sampleRate, room);

  @override
  List<Object?> get props => [stretch, frames, sampleRate];
}
