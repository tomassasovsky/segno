import 'dart:async';
import 'dart:math' as math;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/application/audio_export.dart';

part 'save_audio_state.dart';

/// Owns Library > Audio > Save audio (#1202): which recorded tracks go into
/// one WAV of the `Saved audio` folder, its length, tails and name, whether
/// the effects on All tracks are in it, and the save itself.
///
/// The engine measures every choice, so the length and what the file leaves
/// out are shown before the save. The save works from a frozen copy of the
/// tracks: playing or recording on does not change the file. Closing the
/// cubit cancels it, and a cancelled or failed save leaves no file.
class SaveAudioCubit({
  required final LooperRepository _looper,
  required final PerformanceRepository _performance,
  required final GuardRegistry _guards,
  required String name,
  required Iterable<String> taken,
}) extends Cubit<SaveAudioState> {
  /// Starts with every recorded track chosen and the name [name], numbered
  /// when it is among [taken].
  this
    : super(
        SaveAudioState(
          name: freeSavedAudioName(name, _lower(taken)),
          taken: _lower(taken),
        ),
      ) {
    final rig = _looper.state;
    _readRig(
      rig,
      state.copyWith(
        chosen: {
          for (final track in rig.tracks)
            if (track.hasContent) track.channel,
        },
      ),
    );
    _rig = _looper.looperState.listen((rig) => _readRig(rig, state));
  }

  /// The most frames a WAV file's 32-bit sizes can count, two float samples
  /// each.
  static const int maxFrames = (0xFFFFFFFF - 44) ~/ 8;

  /// How soon tracks that something else holds are measured again: letting go
  /// of them changes nothing in the [LooperState].
  static const Duration _measureAgain = Duration(milliseconds: 500);

  late final StreamSubscription<LooperState> _rig;
  Timer? _heldTracks;
  _MeasuredRig? _seen;
  RenderJob? _job;
  bool _cancelled = false;

  static Set<String> _lower(Iterable<String> names) => {
    for (final name in names) name.toLowerCase(),
  };

  /// Shows [next] on [rig], measured again when the tracks or the tempo
  /// moved.
  void _readRig(LooperState rig, SaveAudioState next) {
    final measured = _MeasuredRig(rig);
    if (measured == _seen) return;
    _seen = measured;
    Set<int> where(bool Function(Track track) test) => {
      for (final track in rig.tracks)
        if (test(track)) track.channel,
    };
    _show(
      SaveAudioState(
        name: next.name,
        taken: next.taken,
        trackCount: rig.tracks.length,
        recorded: where((track) => track.hasContent),
        capturing: where((track) => track.isCapturing),
        transposed: where((track) => track.transpose.effective != 0),
        atOtherSpeed: rig.speed != SpeedFactor.normal,
        hasGrid: rig.transport.framesPerBar(rig.status.sampleRate) != null,
        chosen: next.chosen,
        render: next.render,
        percent: next.percent,
        problem: next.problem,
        savedPath: next.savedPath,
      ),
    );
  }

  /// Shows [next] with the engine's verdict on it.
  void _show(SaveAudioState next) {
    final render = next.render.copyWith(
      sources: next.chosen.intersection(next.available),
    );
    final measured = render.sources.isEmpty
        ? null
        : _looper.measureRender(render, maxFrames: maxFrames);
    _heldTracks?.cancel();
    _heldTracks = measured?.result == EngineResult.notReady
        ? Timer(_measureAgain, () => _show(state))
        : null;
    double? longest;
    if (measured?.result == EngineResult.noCommonCycle) {
      // One alone always has a cycle: its own.
      for (final source in render.sources) {
        final alone = _looper
            .measureRender(SelectedRender(sources: {source}))
            .plan
            ?.bars;
        if (alone != null) longest = math.max(longest ?? 0, alone);
      }
    }
    emit(
      SaveAudioState(
        name: next.name,
        taken: next.taken,
        trackCount: next.trackCount,
        recorded: next.recorded,
        capturing: next.capturing,
        transposed: next.transposed,
        atOtherSpeed: next.atOtherSpeed,
        hasGrid: next.hasGrid,
        chosen: next.chosen,
        render: render,
        verdict: measured?.result,
        plan: measured?.plan,
        longestBars: longest,
        percent: next.percent,
        problem: next.problem,
        savedPath: next.savedPath,
      ),
    );
  }

  /// Takes a new choice, which forgets why the last save failed. Ignored
  /// while a save runs.
  void _choose({Set<int>? chosen, SelectedRender? render}) {
    if (state.saving) return;
    _show(state.copyWith(chosen: chosen, render: render, problem: () => null));
  }

  /// Chooses track [channel], or lets it go.
  void toggleTrack(int channel) {
    if (!state.available.contains(channel)) return;
    final chosen = {...state.chosen};
    if (!chosen.remove(channel)) chosen.add(channel);
    _choose(chosen: chosen);
  }

  /// Chooses every track that can be saved, or none when all are.
  void toggleAll() =>
      _choose(chosen: state.allChosen ? const {} : state.available);

  /// Saves the tracks' common cycle.
  void useCommonCycle() =>
      _choose(render: state.render.copyWith(clearLength: true));

  /// Saves [bars] whole bars.
  void chooseLength(int bars) =>
      _choose(render: state.render.copyWith(lengthBars: bars));

  /// Whether the effects on All tracks are in the file.
  void includeMixFx({required bool on}) =>
      _choose(render: state.render.copyWith(mixFx: on));

  /// Chooses what becomes of the effects' tails at the end.
  void chooseTails(RenderTailRule tails) =>
      _choose(render: state.render.copyWith(tails: tails));

  /// Names the file [name], which is not taken.
  void rename(String name) {
    if (state.saving) return;
    emit(state.copyWith(name: savedAudioFileName(name), problem: () => null));
  }

  /// Saves the file. [purpose] names the save to what it holds up.
  Future<void> save({required String purpose}) async {
    if (state.saving) return;
    // Not every edit on a track moves the LooperState.
    _show(state.copyWith(problem: () => null));
    final plan = state.plan;
    if (plan == null) return;
    final render = state.render;
    _cancelled = false;
    emit(state.copyWith(percent: () => 0));
    String? path;
    String? saved;
    SaveAudioProblem? problem;
    OperationGuard? writing;
    try {
      path = await _performance.prepareSavedAudio(
        state.name,
        frames: plan.frames,
      );
      if (!_cancelled) {
        writing = _guards.enter(
          GuardKind.sessionWrite,
          GuardScope.internal(item: path),
          purpose: purpose,
        );
        final result = await _write(render, path);
        if (!_cancelled) {
          if (result.isOk) {
            saved = path;
          } else {
            problem = SaveAudioProblem.of(result);
          }
        }
      }
    } on SavedAudioNameTaken {
      problem = SaveAudioProblem.nameTaken;
    } on SavedAudioNoSpace {
      problem = SaveAudioProblem.noSpace;
    } on GuardRefused {
      problem = SaveAudioProblem.busy;
    } on Object {
      problem = SaveAudioProblem.failed;
    } finally {
      writing?.release();
    }
    if (saved == null && writing != null) {
      // The engine can finish the file and still not report it saved: a cancel
      // or a stopped device came in between.
      try {
        await _performance.deleteSavedAudio(path!);
      } on Object {
        // It stays, whole, in the list.
      }
    }
    if (isClosed) return;
    emit(
      state.copyWith(
        percent: () => null,
        problem: () => problem,
        taken: problem == SaveAudioProblem.nameTaken
            ? {...state.taken, state.name.toLowerCase()}
            : null,
        savedPath: saved,
      ),
    );
  }

  /// Renders into [path] and answers how it ended.
  Future<EngineResult> _write(SelectedRender render, String path) async {
    final (:result, :job) = _looper.renderToFile(render, path);
    if (job == null) return result;
    _job = job;
    final progress = job.progress.listen((progress) {
      if (isClosed || !state.saving) return;
      emit(state.copyWith(percent: () => progress.permille ~/ 10));
    });
    final outcome = await job.outcome;
    _job = null;
    unawaited(progress.cancel());
    return outcome.result;
  }

  /// Stops the save that runs.
  void cancel() {
    _cancelled = true;
    _job?.cancel();
  }

  @override
  Future<void> close() {
    cancel();
    _heldTracks?.cancel();
    unawaited(_rig.cancel());
    return super.close();
  }
}

/// What a measurement depends on in a [LooperState].
class const _MeasuredRig(final LooperState _rig) extends Equatable {
  @override
  List<Object?> get props => [
    _rig.speed,
    _rig.transport,
    _rig.allTracksChain,
    _rig.tracks,
  ];
}
