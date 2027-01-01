part of 'looper_repository.dart';

extension _Import on LooperRepository {
  /// How much of a file's end may go to make it fit its span: converting the
  /// rate leaves a file made at the loop's tempo a few samples over.
  static const _roundingSeconds = 0.001;

  /// The tempos the engine's grid runs at.
  static const ({double max, double min}) _tempoRange = (min: 30, max: 300);

  TrackImportCheck _checkImport(
    EngineSnapshot s,
    TrackImportFile file,
    TrackImportTiming timing, {
    int? track,
  }) {
    const refused = TrackImportCheck.refused;
    final limit = _loopLimitFrames;
    if (limit == null) return refused(TrackImportRefusal.notRunning);
    if (track != null && s.tracks[track].state != engine.TrackState.empty) {
      return refused(TrackImportRefusal.trackNotEmpty);
    }
    if (s.clockSync.state != engine.ClockState.internal) {
      return refused(TrackImportRefusal.externalClock);
    }
    final frames = file.framesAt(s.sampleRate);
    final alone = _definesLoop(s, track);
    if (timing case FileTempoTiming(:final bars)) {
      final bpm = file.bpmFor(bars, beatsPerBar: s.tsNum);
      if (bpm < _tempoRange.min || bpm > _tempoRange.max) {
        return refused(TrackImportRefusal.tempoRange);
      }
      // As the tempo reads on screen, to a tenth.
      final same =
          s.tempoSource.toRepo != TempoSource.none &&
          (bpm * 10).round() == (s.tempoBpm * 10).round();
      if (!alone && !same) return refused(TrackImportRefusal.otherTiming);
    }
    var span = frames;
    final mode = s.looperMode.toRepo;
    if (!alone && mode != LooperMode.free && mode != LooperMode.song) {
      final loop = s.masterLengthFrames;
      if (loop <= 0) return refused(TrackImportRefusal.loopRecording);
      final slack = (s.sampleRate * _roundingSeconds).round();
      final fitting = [
        // Sync and Band: half, one, two or four loops.
        if (mode != LooperMode.multi && loop.isEven) loop ~/ 2,
        loop,
        if (mode != LooperMode.multi) ...[loop * 2, loop * 4],
      ].where((span) => frames <= span + slack && _spanFits(s, span));
      if (fitting.isEmpty) {
        // One over the limit says so: no other length would help it.
        return refused(
          frames > limit
              ? TrackImportRefusal.overMaximum
              : TrackImportRefusal.longerThanLoop,
        );
      }
      span = fitting.first;
    }
    if (span > limit) return refused(TrackImportRefusal.overMaximum);
    return TrackImportCheck.fits(frames: span, seconds: span / s.sampleRate);
  }

  /// Whether a take of [span] frames stands beside the one the others are
  /// counted from in Sync and Band: 1/2, 1, 2 or 4 of it. That is the primary
  /// track's, or the lowest one while the primary is empty, and it may be a
  /// half or several loops long. The engine's own rule (le_mode_laps_fit).
  bool _spanFits(EngineSnapshot s, int span) {
    if (s.looperMode.toRepo == LooperMode.multi) return true;
    final takes = s.tracks.indexed.where((it) => it.$2.lengthFrames > 0);
    final base =
        takes.where((it) => it.$1 == s.primaryTrack).firstOrNull?.$2 ??
        takes.firstOrNull?.$2;
    if (base == null) return true;
    // Each in its own loops: a tempo change leaves a take on its old one.
    final loop = s.masterLengthFrames;
    final own = span * (base.spanFrames > 0 ? base.spanFrames : loop);
    final other = base.lengthFrames * loop;
    return own * 2 == other ||
        own == other ||
        own == other * 2 ||
        own == other * 4;
  }

  /// Whether a file on [track] may define the loop, as a first recording
  /// there would: no other track has audio, or an undone take that its Redo
  /// brings back onto the loop. The engine's own rule (le_import_admit).
  bool _definesLoop(EngineSnapshot s, int? track) {
    // An undone import or Bounce took the loop along: its Redo needs none.
    final gone = s.masterLengthFrames <= 0;
    return s.tracks.indexed
        .where((it) => it.$1 != track)
        .every(
          (it) =>
              it.$2.state == engine.TrackState.empty &&
              (gone ||
                  it.$2.redoDepth == 0 ||
                  _engine.undoRestoresClear(channel: it.$1)),
        );
  }

  Future<TrackImportOutcome> _importIntoTrack(
    AudioDecoder decoder,
    TrackImportFile file,
    TrackImportTiming timing, {
    required int track,
  }) async {
    if (_transportReserved) {
      return const TrackImportFailed(EngineResult.notReady);
    }
    final session = _sessionRevision;
    final rig = _engine.snapshot();
    final first = _checkImport(rig, file, timing, track: track);
    if (first.refusal case final refusal?) return TrackImportRefused(refusal);
    final DecodedAudio audio;
    try {
      audio = await decoder.decode(
        file.path,
        sampleRate: rig.sampleRate,
        maxFrames: file.framesAt(rig.sampleRate) > first.frames
            ? first.frames
            : 0,
      );
    } on EngineException catch (error) {
      return TrackImportFailed(error.result.toRepo);
    }
    try {
      final ready = await _reserveBounce({track});
      if (!ready.isOk) return TrackImportFailed(ready);
      // The rig may have changed since.
      final now = _engine.snapshot();
      final check = _checkImport(now, file, timing, track: track);
      if (check.refusal case final refusal?) {
        _bounceTracks = const {};
        return TrackImportRefused(refusal);
      }
      // Another session's tracks are not the ones the player chose from.
      if (session != _sessionRevision || now.sampleRate != audio.sampleRate) {
        _bounceTracks = const {};
        return const TrackImportFailed(EngineResult.tracksChanged);
      }
      final result = await _sendImport(
        audio,
        track: track,
        frames: check.frames,
        bars: switch (timing) {
          FileTempoTiming(:final bars) when _definesLoop(now, track) => bars,
          _ => 0,
        },
      );
      return result.isOk
          ? const TrackImportLanded()
          : TrackImportFailed(result);
    } finally {
      audio.dispose();
    }
  }

  Future<EngineResult> _sendImport(
    DecodedAudio audio, {
    required int track,
    required int frames,
    required int bars,
  }) {
    final side = _bounceSide(track).bounced(keepsTrack: true);
    final chains = _bounceChains(track, side);
    return _admitBounce(
      () {
        // The notes give way before the engine can run them (SEG-341).
        _bounceFx = _bounceFxOf(track, side, chains);
        _fitNotes();
        final admission = _engine.importAudio(
          ImportRequest(
            audio: audio,
            destination: track,
            lengthFrames: frames,
            bars: bars,
            topology: side.topology(track),
            laneFx: chains.lanes,
            trackFx: chains.track,
          ),
        );
        if (!admission.result.isOk) {
          chains.prepared.forEach(_engine.discardPreparedPlugin);
        }
        return admission;
      },
      landed: () {
        final was = _bounceSide(track);
        _adoptBounceSide(track, side, chains: chains);
        (_bounceUndo[track] ??= []).add((side: was, import: true));
        _bounceRedo.remove(track);
        // The track's next Undo is the import's now, never an older Bounce's.
        _bouncesIn.removeWhere((old) => old.destination == track);
        _bouncesOut.removeWhere((old) => old.destination == track);
        _bounceTracks = const {};
      },
    );
  }
}
