part of 'looper_repository.dart';

extension _Import on LooperRepository {
  /// How much of a file's end may go to make it fit its span: converting the
  /// rate leaves a file made at the loop's tempo a few samples over.
  static const _roundingSeconds = 0.001;

  /// The tempos the engine's grid runs at.
  static const ({double max, double min}) _tempoRange = (min: 30, max: 300);

  /// How far a file may be stretched, as its new length over its own. Further
  /// out a drum groove smears.
  static const ({double max, double min}) _stretchRange = (min: 0.5, max: 2);

  /// How far an external clock's tempo may read from the one a file was
  /// stretched to, in BPM: it moves a little on every beat. Further off, the
  /// engine refuses the file, since the clock would retime it.
  static const _clockSlack = 0.05;

  /// How much of the work the read is, where a stretch follows it.
  static const _readShare = 0.25;

  TrackImportCheck _checkImport(
    EngineSnapshot s,
    TrackImportLength file,
    TrackImportTiming timing, {
    int? track,
  }) {
    const refused = TrackImportCheck.refused;
    final limit = _loopLimitFrames;
    if (limit == null) return refused(TrackImportRefusal.notRunning);
    if (track != null && s.tracks[track].state != engine.TrackState.empty) {
      return refused(TrackImportRefusal.trackNotEmpty);
    }
    final alone = _definesLoop(s, track);
    final clock = s.clockSync.state;
    if (clock != engine.ClockState.internal) {
      if (timing is! AdaptTiming) {
        return refused(TrackImportRefusal.externalClock);
      }
      // An empty rig gets the clock's tempo a beat after the clock is steady.
      // Until then it has none, or the one from before the clock was lost.
      if (clock != engine.ClockState.synced ||
          (alone &&
              (s.tempoSource.toRepo != TempoSource.external ||
                  (s.clockSync.bpm - s.tempoBpm).abs() > 1))) {
        return refused(TrackImportRefusal.clockNotSynced);
      }
    }
    var frames = file.framesAt(s.sampleRate);
    if (timing case AdaptTiming(:final bars)) {
      // While a first loop's tempo settles, its bars may still change.
      if (s.tempoSettling || s.tempoSource.toRepo == TempoSource.none) {
        return refused(TrackImportRefusal.noTempo);
      }
      final adapted = _barFrames(s, bars, alone: alone);
      final stretch = adapted / frames;
      if (!(stretch >= _stretchRange.min && stretch <= _stretchRange.max)) {
        return refused(TrackImportRefusal.tooFar);
      }
      frames = adapted;
    }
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

  /// How long [bars] bars are: counted in the loop's own beats where there is
  /// one, so that whole loops come out exact, and at the tempo otherwise.
  int _barFrames(EngineSnapshot s, int bars, {required bool alone}) {
    final mode = s.looperMode.toRepo;
    final beats = bars * s.tsNum;
    final shared = mode != LooperMode.free && mode != LooperMode.song;
    return !alone && shared && s.loopBeats > 0
        ? (beats * s.masterLengthFrames / s.loopBeats).round()
        : (beats * 60 * s.sampleRate / s.tempoBpm).round();
  }

  /// The length [timing] stretches a file to, for a take of [span] frames on
  /// [track]; null when it leaves the file as it is.
  int? _adaptedFrames(
    EngineSnapshot s,
    TrackImportTiming timing, {
    required int track,
    required int span,
  }) => switch (timing) {
    AdaptTiming(:final bars) => math.min(
      _barFrames(s, bars, alone: _definesLoop(s, track)),
      span,
    ),
    FileTempoTiming() || UnchangedTiming() => null,
  };

  /// Whether a file stretched to [length] frames still follows the external
  /// clock, whose tempo has moved a little since. Not beside a shared loop:
  /// there it must have that loop's length to the frame.
  bool _clockKeeps(
    EngineSnapshot s,
    TrackImportTiming timing, {
    required int track,
    required int? length,
  }) {
    if (length == null ||
        timing is! AdaptTiming ||
        s.clockSync.state == engine.ClockState.internal) {
      return false;
    }
    final mode = s.looperMode.toRepo;
    if (mode != LooperMode.free &&
        mode != LooperMode.song &&
        !_definesLoop(s, track)) {
      return false;
    }
    final bpm = timing.bars * s.tsNum * 60 * s.sampleRate / length;
    return (bpm - s.tempoBpm).abs() <= _clockSlack;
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
    required bool Function()? cancelled,
    required void Function(double fraction)? onProgress,
  }) async {
    if (_transportReserved) {
      return const TrackImportFailed(EngineResult.notReady);
    }
    final session = _sessionRevision;
    final rig = _engine.snapshot();
    final first = _checkImport(rig, file, timing, track: track);
    if (first.refusal case final refusal?) return TrackImportRefused(refusal);
    int? adapted(EngineSnapshot s, TrackImportCheck check) =>
        _adaptedFrames(s, timing, track: track, span: check.frames);
    final stretched = adapted(rig, first);
    final reading = stretched == null ? 1.0 : _readShare;
    DecodedAudio audio;
    try {
      audio = await decoder.decode(
        file.path,
        sampleRate: rig.sampleRate,
        maxFrames:
            stretched == null && file.framesAt(rig.sampleRate) > first.frames
            ? first.frames
            : 0,
        cancelled: cancelled,
        onProgress: (done) => onProgress?.call(done * reading),
      );
      if (stretched != null) {
        final source = audio;
        try {
          audio = await decoder.adapt(
            source,
            frames: stretched,
            cancelled: cancelled,
            onProgress: (done) =>
                onProgress?.call(reading + done * (1 - reading)),
          );
        } finally {
          source.dispose();
        }
      }
    } on AudioLoadCancelled {
      return const TrackImportCancelled();
    } on EngineException catch (error) {
      return TrackImportFailed(error.result.toRepo);
    }
    try {
      final ready = await _reserveBounce({track});
      if (cancelled?.call() ?? false) {
        if (ready.isOk) _bounceTracks = const {};
        return const TrackImportCancelled();
      }
      if (!ready.isOk) return TrackImportFailed(ready);
      // The rig may have changed since.
      final now = _engine.snapshot();
      final check = _checkImport(now, file, timing, track: track);
      if (check.refusal case final refusal?) {
        _bounceTracks = const {};
        return TrackImportRefused(refusal);
      }
      // Another session's tracks are not the ones the player chose from, and
      // a file stretched to another tempo does not fit this one.
      final same = adapted(now, check) == stretched;
      if (session != _sessionRevision ||
          now.sampleRate != audio.sampleRate ||
          !(same ||
              _clockKeeps(now, timing, track: track, length: stretched))) {
        _bounceTracks = const {};
        return const TrackImportFailed(EngineResult.tracksChanged);
      }
      final result = await _sendImport(
        audio,
        track: track,
        frames: same ? check.frames : audio.frames,
        bars: switch (timing) {
          FileTempoTiming(:final bars) when _definesLoop(now, track) => bars,
          // A tempo the player set stays. One that an undone take left behind
          // goes with that take, so the file brings it again. An external
          // clock's takes the file's exact length, so that they stay together.
          AdaptTiming(:final bars)
              when const {
                    TempoSource.derived,
                    TempoSource.external,
                  }.contains(now.tempoSource.toRepo) &&
                  _definesLoop(now, track) =>
            bars,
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
