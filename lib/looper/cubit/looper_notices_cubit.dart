import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

/// What the looper refused or warned about, from any control surface.
///
/// [serial] counts notices, so the same notice twice in a row is two
/// states and the shell says it twice.
sealed class LooperNotice extends Equatable {
  const new({required this.serial});

  /// This notice's place in the run since the cubit started.
  final int serial;
}

/// The looper refused an undo or a redo.
final class RecoveryRefusedNotice extends LooperNotice {
  /// Creates a [RecoveryRefusedNotice] for [refusal].
  const new({required super.serial, required this.refusal});

  /// What was asked and why it was refused.
  final RecoveryRefusal refusal;

  @override
  List<Object?> get props => [serial, refusal.action, refusal.result];
}

/// What the looper says on a track: why its press was lost, or what it did
/// to the take.
enum TrackNoticeKind {
  /// A Record press on a track with no recording input.
  inputRequired,

  /// A fresh capture refused twice (#1146).
  recordRefused,

  /// A Record press with the memory full of loops (SEG-300).
  memoryFull,

  /// An overdub on a reversed track.
  overdubRefused,

  /// A record or punch-in while the loop plays at another Speed.
  speedRecordRefused,

  /// An overdub on a transposed track.
  transposeRecordRefused,

  /// A take recorded its input's Post effects into itself (#1713).
  fxTakePrinted,

  /// A length Undo or Redo that did nothing (#1168).
  lengthHistoryRefused,

  /// Auto loop detection trimmed the track's first loop to its beat, and Undo
  /// returns it as pressed (SEG-226).
  autoLoopDetected,

  /// The same with no such Undo: the take ran on into an overdub, or there
  /// was no room to keep the press.
  autoLoopDetectedNoUndo,
}

/// A notice said on one track.
final class TrackLooperNotice extends LooperNotice {
  /// Creates a [TrackLooperNotice] of [kind] on [channel].
  const new({required super.serial, required this.kind, required this.channel});

  /// What happened.
  final TrackNoticeKind kind;

  /// The track it happened on.
  final int channel;

  @override
  List<Object?> get props => [serial, kind, channel];
}

/// The looper refused a tempo tap.
final class TapTempoRefusedNotice extends LooperNotice {
  /// Creates a [TapTempoRefusedNotice] for [result].
  const new({required super.serial, required this.result});

  /// Why it was refused.
  final EngineResult result;

  @override
  List<Object?> get props => [serial, result];
}

/// Outputs that met a damaged signal, which the engine silenced (SEG-73).
final class OutputFaultNotice extends LooperNotice {
  /// Creates an [OutputFaultNotice] for [outputs].
  const new({required super.serial, required this.outputs});

  /// Every output with a run of faults on, lowest first, as stereo pairs
  /// from 0.
  final List<int> outputs;

  @override
  List<Object?> get props => [serial, outputs];
}

/// Follows the looper's refusals and warnings for the shell to say.
///
/// Null until the first one.
class LooperNoticesCubit extends Cubit<LooperNotice?> {
  /// Follows [repository]'s refusal and warning streams.
  new({required LooperRepository repository}) : super(null) {
    void onTrack(TrackNoticeKind kind, int channel) =>
        emit(TrackLooperNotice(serial: _next, kind: kind, channel: channel));
    _subscriptions = [
      repository.recoveryRefusals.listen(
        (refusal) =>
            emit(RecoveryRefusedNotice(serial: _next, refusal: refusal)),
      ),
      repository.recordingInputRequired.listen(
        (channel) => onTrack(TrackNoticeKind.inputRequired, channel),
      ),
      repository.recordRefusals.listen(
        (channel) => onTrack(TrackNoticeKind.recordRefused, channel),
      ),
      repository.memoryRefusals.listen(
        (channel) => onTrack(TrackNoticeKind.memoryFull, channel),
      ),
      repository.overdubRefusals.listen(
        (channel) => onTrack(TrackNoticeKind.overdubRefused, channel),
      ),
      repository.speedRecordRefusals.listen(
        (channel) => onTrack(TrackNoticeKind.speedRecordRefused, channel),
      ),
      repository.transposeRecordRefusals.listen(
        (channel) => onTrack(TrackNoticeKind.transposeRecordRefused, channel),
      ),
      repository.fxTakePrinted.listen(
        (channel) => onTrack(TrackNoticeKind.fxTakePrinted, channel),
      ),
      repository.lengthHistoryRefusals.listen(
        (channel) => onTrack(TrackNoticeKind.lengthHistoryRefused, channel),
      ),
      repository.takeSnaps.listen(
        (snap) => onTrack(
          snap.undoKeepsPress
              ? TrackNoticeKind.autoLoopDetected
              : TrackNoticeKind.autoLoopDetectedNoUndo,
          snap.channel,
        ),
      ),
      repository.tapTempoRefusals.listen(
        (result) => emit(TapTempoRefusedNotice(serial: _next, result: result)),
      ),
      repository.outputFaults.listen(_onOutputFaults),
    ];
  }

  late final List<StreamSubscription<Object>> _subscriptions;

  /// How long an output must be clean before its next fault is news. Longer
  /// than the warning stays up, so a source that is bad now and then does not
  /// repeat it.
  static const faultRunEnd = Duration(seconds: 30);

  /// The outputs with a run of faults on, and the timer that ends each run.
  final _faultRuns = <int, Timer>{};

  /// Says a fault once a run: when an output joins, all with a run on are
  /// named, since the newest warning replaces the last.
  void _onOutputFaults(List<int> outputs) {
    final joined = outputs.any((bus) => !_faultRuns.containsKey(bus));
    for (final bus in outputs) {
      _faultRuns[bus]?.cancel();
      _faultRuns[bus] = Timer(faultRunEnd, () => _faultRuns.remove(bus));
    }
    if (!joined) return;
    emit(
      OutputFaultNotice(
        serial: _next,
        outputs: _faultRuns.keys.toList()..sort(),
      ),
    );
  }

  /// Ends every run: another device opened, whose outputs are not the ones
  /// that met the faults.
  void endOutputFaultRuns() {
    for (final timer in _faultRuns.values) {
      timer.cancel();
    }
    _faultRuns.clear();
  }

  int get _next => (state?.serial ?? 0) + 1;

  @override
  Future<void> close() async {
    final cancelled = [
      for (final subscription in _subscriptions) subscription.cancel(),
    ];
    endOutputFaultRuns();
    await Future.wait(cancelled);
    return await super.close();
  }
}
