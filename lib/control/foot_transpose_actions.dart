import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/model/foot_transpose.dart';

/// Stateless Transpose semantics over the callback-owned pitches.
/// Control owns contacts and selection; this component caches nothing.
class FootTransposeActions {
  /// Connects the shared repository without introducing a new lifetime.
  const new({required this.repository});

  /// Callback-owned pitches, their bypass and their receipts.
  final LooperRepository repository;

  /// Reads the same projection used by the screen, without retaining it.
  FootTransposeProjection project(
    FootTransposeSelection selection, {
    required int bank,
    LooperState? looper,
  }) => projectFootTranspose(looper ?? repository.state, selection, bank: bank);

  /// Moves every recorded track of [channels] by [delta] semitones (+1 or
  /// -1), or none of them: the tracks keep their distance from each other, so
  /// one at the limit or busy holds the rest. Null when they moved. Shared by
  /// the Transpose surface and the assigned Transpose actions.
  Future<FootTransposeRefusal?> step(Set<int> channels, int delta) async {
    final projection = _targets(channels);
    final targets = projection.selected;
    if (targets.isEmpty) return FootTransposeRefusal.empty;
    if (projection.atLimit(delta)) return FootTransposeRefusal.limit;
    if (targets.any((track) => track.busy)) return FootTransposeRefusal.busy;
    return await _together(
      targets,
      (track) =>
          repository.transposeTrack(channel: track.channel, delta: delta),
    );
  }

  /// Returns every recorded track of [channels] to its recorded pitch, or
  /// none of them while one is busy. Null when they are there.
  Future<FootTransposeRefusal?> reset(Set<int> channels) async {
    final targets = [
      for (final track in _targets(channels).selected)
        if (track.stored != 0) track,
    ];
    if (targets.any((track) => track.busy)) return FootTransposeRefusal.busy;
    return await _together(
      targets,
      (track) =>
          repository.installTranspose(channel: track.channel, semitones: 0),
    );
  }

  /// Runs [change] on every one of [targets]. The engine answers for each
  /// track on its own and may refuse one the last poll showed free (a
  /// punch-out still fading), so then every target gets its earlier pitch
  /// back. Every one, since a request whose receipt expired may still be
  /// queued: the engine runs them in order, so the earlier pitch comes last.
  /// Another Session opened meanwhile has its own tracks: they are left alone.
  /// One that fails to load restarts the engine empty, so nothing is left to
  /// put back.
  Future<FootTransposeRefusal?> _together(
    List<FootTransposeTrack> targets,
    Future<EngineResult> Function(FootTransposeTrack) change,
  ) async {
    final session = repository.sessionRevision;
    final results = await Future.wait(targets.map(change));
    final refusal = _refusalOf(results);
    if (refusal != null && repository.sessionRevision == session) {
      await Future.wait([
        for (final track in targets)
          repository.installTranspose(
            channel: track.channel,
            semitones: track.stored,
          ),
      ]);
    }
    return refusal;
  }

  /// Turns every track's Transpose off, its pitch kept, or back on.
  Future<FootTransposeRefusal?> toggleBypass() async => _refusalOf([
    await repository.setTransposeBypass(
      bypassed: !repository.state.transposeBypass,
    ),
  ]);

  FootTransposeProjection _targets(Set<int> channels) =>
      project(FootTransposeSelection(channels: channels), bank: 0);

  /// The engine's own limit answers a step that raced an earlier one.
  FootTransposeRefusal? _refusalOf(List<EngineResult> results) {
    if (results.every((result) => result.isOk)) return null;
    return results.contains(EngineResult.capacity)
        ? FootTransposeRefusal.limit
        : FootTransposeRefusal.busy;
  }
}
