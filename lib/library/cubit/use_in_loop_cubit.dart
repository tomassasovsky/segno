import 'dart:async';
import 'dart:math' as math;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

part 'use_in_loop_state.dart';

/// The `Use in loop` sheet (SEG-225): which empty track a file goes to, how it
/// is timed, and how many bars it is. It follows the rig while it is open.
class UseInLoopCubit({
  required final LooperRepository _looper,
  required TrackImportLength file,
}) extends Cubit<UseInLoopState> {
  /// Creates a [UseInLoopCubit], on the choices the rig suggests.
  this : super(_opening(_looper, file)) {
    _rig = Timer.periodic(_refreshEvery, (_) => _refresh());
  }

  /// How often the rig is read. The looper's own updates come at the screen's
  /// rate, and do not say when an external clock gets steady.
  static const _refreshEvery = Duration(milliseconds: 100);

  /// The most bars the stepper counts.
  static const maxBars = 999;

  /// The tempo a file's bars are first guessed from, as a first take's are.
  static const _usualBpm = 120;

  late final Timer _rig;

  static UseInLoopState _opening(
    LooperRepository looper,
    TrackImportLength file,
  ) {
    final rig = looper.lastState;
    final empty = rig.tracks.every((t) => t.state == TrackState.empty);
    final bars = (file.seconds * _usualBpm / 60 / rig.transport.tsNum)
        .round()
        .clamp(1, maxBars);
    final state = UseInLoopState(
      file: file,
      bars: bars,
      track: empty && rig.tracks.isNotEmpty ? 0 : null,
      timing: empty ? LoopTiming.fileTempo : LoopTiming.unchanged,
    );
    final read = _read(looper, state);
    return read.clockOwned
        ? _read(looper, read.copyWith(timing: LoopTiming.adapt))
        : read;
  }

  /// [state] with what the rig allows now.
  static UseInLoopState _read(LooperRepository looper, UseInLoopState state) {
    final rig = looper.lastState;
    final transport = rig.transport;
    final empty = [for (final t in rig.tracks) t.state == TrackState.empty];
    final chosen = state.track;
    final track = chosen != null && chosen < empty.length && empty[chosen]
        ? chosen
        : null;
    TrackImportRefusal? refusal(TrackImportTiming timing) =>
        looper.checkImport(state.file, timing, track: track).refusal;
    final mode = transport.looperMode;
    final shared = mode != LooperMode.free && mode != LooperMode.song;
    final loopBars = shared && empty.contains(false) ? transport.loopBars : 0;
    final unchanged = refusal(const UnchangedTiming());
    // The bars that fill the longest take the loop allows, when the file can
    // be stretched to them: Sync and Band take four loops.
    final fill = loopBars * (mode == LooperMode.multi ? 1 : 4);
    return state.withRig(
      track: track,
      emptyTracks: empty,
      // While a first loop's tempo settles, its bars may still change.
      bpm: transport.tempoSettling || transport.tempoSource == TempoSource.none
          ? 0
          : transport.tempoBpm,
      beatsPerBar: transport.tsNum,
      beatUnit: transport.tsDen,
      loopBars: loopBars,
      maxLoopSeconds: looper.maxLoopSeconds,
      refusals: {
        LoopTiming.fileTempo: ?refusal(FileTempoTiming(bars: state.bars)),
        LoopTiming.adapt: ?refusal(AdaptTiming(bars: state.bars)),
        LoopTiming.unchanged: ?unchanged,
      },
      fitsInBars:
          unchanged == TrackImportRefusal.longerThanLoop &&
              fill > 0 &&
              refusal(AdaptTiming(bars: fill)) == null
          ? fill
          : null,
    );
  }

  void _refresh() => emit(_read(_looper, state));

  /// Puts the file on [track], which has to be empty.
  void chooseTrack(int track) {
    if (!state.emptyTracks[track]) return;
    emit(_read(_looper, state.copyWith(track: track)));
  }

  /// Times the file as [timing], when the rig allows it.
  void chooseTiming(LoopTiming timing) {
    if (!state.choosable(timing)) return;
    emit(state.copyWith(timing: timing));
  }

  /// Counts [by] bars more in the file. The new count has to be confirmed.
  void stepBars(int by) {
    final bars = math.max(1, math.min(state.bars + by, maxBars));
    if (bars == state.bars) return;
    emit(_read(_looper, state.copyWith(bars: bars, confirmed: false)));
  }

  /// `Use bar count`: the player says that the count is right.
  void confirmBars() => emit(state.copyWith(confirmed: true));

  @override
  Future<void> close() {
    _rig.cancel();
    return super.close();
  }
}
