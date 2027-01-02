import 'dart:async';
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:backing_repository/src/backing_asset_store.dart';
import 'package:backing_repository/src/engine_contract.dart';
import 'package:backing_repository/src/models/backing_failure.dart';
import 'package:backing_repository/src/models/backing_player_state.dart';
import 'package:backing_repository/src/models/backing_transport.dart';
import 'package:segno_engine/segno_engine.dart'
    hide BackingEnd, BackingEndEvent, BackingTransport, EngineResult;

/// Drives the engine's backing voice (#1200 plan, Part 4): loads, staging,
/// transport, mix and End, across engine restarts, without leaking a decoded
/// buffer.
///
/// Owns what the engine cannot: which asset each engine token names, the
/// desired mix and End to replay after a configure or reopen, a load in
/// progress (which a later load, Stop or Clear supersedes, freeing its
/// result), and the one retry a load gets when the engine reads NOT_READY (a
/// replaced buffer still on its way back). Knows nothing about sessions,
/// pedals or the prepared order.
class BackingRepository {
  /// Creates a [BackingRepository] over [_engine] (whose rate [_metering]
  /// reports: the same engine object in production).
  new({
    required this._engine,
    required this._metering,
    required this._decoder,
    required this._store,
    this._pollInterval = const Duration(milliseconds: 50),
    this._retryDelay = const Duration(milliseconds: 10),
    this._retries = 8,
  }) {
    _epoch = _engine.backingState().epoch;
    _readDevice();
  }

  /// The repository over one engine object that both plays the voice and
  /// reports its rate: the app's engine.
  factory forEngine(
    AudioEngine engine, {
    required AudioDecoder decoder,
    required BackingAssetStore store,
  }) => BackingRepository(
    engine: engine,
    metering: engine,
    decoder: decoder,
    store: store,
  );

  final BackingControl _engine;
  final EngineMetering _metering;
  final AudioDecoder _decoder;
  final BackingAssetStore _store;
  final Duration _pollInterval;
  final Duration _retryDelay;
  final int _retries;

  /// The engine rate, read from a snapshot only when the engine restarts
  /// (an epoch change) or while it reads 0 (not running yet), not on every
  /// refresh (review of P4, L3).
  int _cachedRate = 0;

  /// The device block in frames, read with [_cachedRate].
  int _cachedBlock = 0;

  final _states = StreamController<BackingPlayerState>.broadcast(sync: true);
  final _failures = StreamController<BackingFailure>.broadcast(sync: true);
  final _notices = StreamController<BackingNotice>.broadcast(sync: true);

  BackingPlayerState _state = const BackingPlayerState();
  int _epoch = 0;
  int _nextToken = 1;
  final Map<int, String> _tokens = {};

  /// The bytes each of [_tokens] takes.
  final Map<int, int> _bytes = {};
  static const int _tokenWindow = 16;
  int _loadGeneration = 0;
  int _stageGeneration = 0;
  Timer? _poll;

  /// Polls still owed to the latest command. The engine applies a command in
  /// its next block, after the read made here, so the state is read on for a
  /// while even when nothing plays: long enough for the largest block.
  int _settling = 0;
  static const int _settlePolls = 6;
  bool _disposed = false;

  // The desired settings, replayed after the engine restarts.
  BackingEnd _end = BackingEnd.stop;
  double _level = 1;
  double _pan = 0;
  int _output = 0;
  double _clickPan = 0;

  /// The managed store the player loads from.
  BackingAssetStore get store => _store;

  /// The player now.
  BackingPlayerState get state => _state;

  /// Every change of [state].
  Stream<BackingPlayerState> get states => _states.stream;

  /// Refused loads and stages, for the UI to explain.
  Stream<BackingFailure> get failures => _failures.stream;

  /// Changes the performer must be told about.
  Stream<BackingNotice> get notices => _notices.stream;

  int get _rate {
    if (_cachedRate <= 0) _readDevice();
    return _cachedRate;
  }

  void _readDevice() {
    final snapshot = _metering.snapshot();
    _cachedRate = snapshot.sampleRate;
    _cachedBlock = snapshot.bufferFrames;
  }

  /// The wait between NOT_READY retries: the retries together span two and
  /// a half device blocks, so a large interface block cannot outlast them,
  /// and never less than the configured delay (review of P4, L5).
  Duration get _retryWait {
    if (_cachedRate <= 0 || _cachedBlock <= 0) return _retryDelay;
    final micros =
        (_cachedBlock * 2.5 * Duration.microsecondsPerSecond) /
        (_cachedRate * _retries);
    final wait = Duration(microseconds: micros.ceil());
    return wait > _retryDelay ? wait : _retryDelay;
  }

  /// Loads the asset [digest] (verified against its bytes), replacing the
  /// loaded file once it has decoded; the old one keeps playing until then.
  /// [play] starts it. Returns whether it loaded; a refusal is also reported
  /// on [failures]. A later [load], [stop] or [clear] supersedes it, and so
  /// does [stillWanted] turning false while it decodes: the loaded file stays.
  Future<bool> load(
    String digest, {
    bool play = false,
    String name = '',
    bool Function()? stillWanted,
  }) async {
    final generation = ++_loadGeneration;
    _emit(_state.copyWith(loading: digest));
    final ok = await _install(
      digest,
      name,
      () => generation == _loadGeneration && (stillWanted?.call() ?? true),
      (audio, token) =>
          _engine.backingLoad(audio, item: token, play: play).toRepo,
    );
    if (ok) _handed = digest;
    _settling = _settlePolls;
    // The engine's answer and the end of the load in one state: a state
    // with neither the file loaded nor loading would read as "nothing
    // loaded" (review of P5, M1).
    _refresh(clearLoading: generation == _loadGeneration);
    return ok;
  }

  /// Stages the asset [digest] for End = Next; null clears the stage. A
  /// later [stageNext] supersedes it.
  Future<bool> stageNext(String? digest, {String name = ''}) async {
    final generation = ++_stageGeneration;
    if (digest == null) {
      final result = _engine.backingStageNext(null, item: -1);
      refresh();
      return result.isOk;
    }
    final ok = await _install(
      digest,
      name,
      () => generation == _stageGeneration,
      (audio, token) => _engine.backingStageNext(audio, item: token).toRepo,
    );
    refresh();
    return ok;
  }

  /// Resolves, decodes and hands one asset to the engine through [hand],
  /// retrying a bounded number of times on NOT_READY and re-decoding once
  /// when the engine rate
  /// changed under the decode.
  Future<bool> _install(
    String digest,
    String name,
    bool Function() current,
    EngineResult Function(DecodedAudio audio, int token) hand,
  ) async {
    var label = name;
    try {
      final asset = await _store.resolve(digest, name: name);
      label = asset.name;
      for (var attempt = 0; attempt < 2; attempt++) {
        final rate = _rate;
        if (rate <= 0) {
          throw BackingFailure(
            BackingFailureReason.notRunning,
            name: label,
            digest: digest,
          );
        }
        final audio = await _decoder.decode(asset.path, sampleRate: rate);
        if (!current() || _disposed) {
          audio.dispose();
          return false;
        }
        final token = _nextToken++;
        final bytes = audio.frames * 2 * Float32List.bytesPerElement;
        var result = hand(audio, token);
        // NOT_READY lasts until the callback has applied the previous post
        // and a replaced buffer has finished its fade and come back: up to
        // two device blocks. Retry a bounded number of times, spread over
        // two and a half blocks, rather than once after a guess (review of
        // P4, L1 and L5).
        for (
          var retry = 0;
          retry < _retries && result == EngineResult.notReady;
          retry++
        ) {
          await Future<void>.delayed(_retryWait);
          if (!current() || _disposed) {
            audio.dispose();
            return false;
          }
          result = hand(audio, token);
        }
        if (result.isOk) {
          _tokens[token] = digest;
          _bytes[token] = bytes;
          return true;
        }
        audio.dispose();
        // The interface changed rate while this decoded: decode again.
        if (result == EngineResult.invalid) {
          // The interface may have changed rate under the decode: read it
          // afresh, and decode again when it did.
          _readDevice();
          if (audio.sampleRate != _rate) continue;
        }
        // The file decoded cleanly: a hand-over refusal is about the engine,
        // never the file (review of P4, L2).
        throw BackingFailure(
          BackingFailureReason.ofHandover(result),
          name: label,
          digest: digest,
        );
      }
      throw BackingFailure(
        BackingFailureReason.busy,
        name: label,
        digest: digest,
      );
    } on BackingFailure catch (failure) {
      if (current()) _failures.add(failure);
      return false;
    } on EngineException catch (e) {
      if (current()) {
        _failures.add(
          BackingFailure(
            BackingFailureReason.fromEngine(e.result.toRepo),
            name: label,
            digest: digest,
          ),
        );
      }
      return false;
    }
  }

  /// Plays the loaded file (a resume after a pause).
  ///
  /// An engine restart not yet seen is handled first; while its reload of the
  /// loaded file is still decoding, Play waits for it, so the press is never
  /// spent on the reload (review of P5, M1). A later Pause, Stop or Clear
  /// wins over a Play still waiting (review of P5, L3). Completes when that
  /// reload is done.
  Future<void> play() async {
    refresh();
    final reload = _reload;
    final press = ++_press;
    if (reload == null) {
      _transport(BackingTransportOp.play);
      return;
    }
    if (await reload && !_disposed && press == _press) {
      _transport(BackingTransportOp.play);
    }
  }

  /// The reload a restart started, while it decodes.
  Future<bool>? _reload;

  /// The file handed to the engine last, until the engine reports it loaded:
  /// a restart in between reloads it, not the one before it.
  String? _handed;

  /// Counts transport presses, so a Play waiting on [_reload] runs only if
  /// nothing was pressed after it: the last press wins.
  int _press = 0;

  /// Pauses, keeping the position.
  void pause() {
    _press++;
    _transport(BackingTransportOp.pause);
  }

  /// Stops and rewinds; a load in progress is cancelled (its result is
  /// freed, the old file stays loaded).
  void stop() {
    _press++;
    _loadGeneration++;
    _emit(_state.copyWith(clearLoading: true));
    _transport(BackingTransportOp.stop);
  }

  void _transport(BackingTransportOp op) {
    if (op == BackingTransportOp.stop) _sought = null;
    _engine.backingTransport(op);
    _settling = _settlePolls;
    refresh();
  }

  /// The bytes the loaded and the staged file take, which [clear] gives back.
  int get heldBytes {
    final s = _engine.backingState();
    return (_bytes[s.item] ?? 0) + (_bytes[s.nextItem] ?? 0);
  }

  /// Unloads the loaded and staged files (cancelling a load in progress).
  void clear() {
    _press++;
    _loadGeneration++;
    _stageGeneration++;
    _handed = null;
    _emit(_state.copyWith(clearLoading: true));
    _engine.backingClear();
    _settling = _settlePolls;
    refresh();
  }

  /// Moves the loaded file to [position], clamped by the engine.
  void seek(Duration position) => _seekTo(_framesOf(position));

  /// Moves the loaded file by [offset]. It counts from a seek the engine has
  /// not applied yet, so quick jumps add up.
  void seekBy(Duration offset) {
    refresh();
    _seekTo((_sought ?? _state.position) + _framesOf(offset));
  }

  /// Where a seek on its way to the engine will land.
  int? _sought;

  int _framesOf(Duration time) =>
      time.inMicroseconds *
      (_state.sampleRate > 0 ? _state.sampleRate : _rate) ~/
      Duration.microsecondsPerSecond;

  void _seekTo(int frame) {
    final last = _state.frames > 0 ? _state.frames - 1 : 0;
    final to = _sought = frame.clamp(0, last);
    _engine.backingSeek(to);
    _settling = _settlePolls;
    refresh();
  }

  /// The End setting.
  void setEnd(BackingEnd mode) {
    _end = mode;
    _engine.setBackingEnd(mode.toEngine);
    refresh();
  }

  /// The backing gain.
  void setLevel(double gain) {
    _level = gain;
    _engine.setBackingLevel(gain);
    refresh();
  }

  /// The backing balance.
  void setPan(double pan) {
    _pan = pan;
    _engine.setBackingPan(pan);
    refresh();
  }

  /// The backing output channel mask.
  void setOutput(int mask) {
    _output = mask;
    _engine.setBackingOutput(mask);
    refresh();
  }

  /// The click's balance (it sums where the backing does, plan D6).
  void setClickPan(double pan) {
    _clickPan = pan;
    _engine.setClickPan(pan);
  }

  /// Reads the engine's voice now: maps its tokens back to digests, replays
  /// the settings and reloads after an engine restart, and keeps polling
  /// while anything is playing or loading, or a command is on its way.
  void refresh() => _refresh();

  void _refresh({bool clearLoading = false}) {
    if (_disposed) return;
    final s = _engine.backingState();
    if (s.epoch != _epoch) {
      _epoch = s.epoch;
      _readDevice();
      if (clearLoading) _emit(_state.copyWith(clearLoading: true));
      _restarted(s);
      return;
    }
    if (_sought case final to?
        when _settling == 0 ||
            _tokens[s.item] != _state.loaded ||
            (s.position >= to && s.position < to + _rate)) {
      _sought = null;
    }
    if (_settling == 0 || _tokens[s.item] == _handed) _handed = null;
    _emit(
      _state.copyWith(
        clearLoading: clearLoading,
        loaded: _tokens[s.item],
        clearLoaded: !_tokens.containsKey(s.item),
        staged: _tokens[s.nextItem],
        clearStaged: !_tokens.containsKey(s.nextItem),
        transport: s.transport.toRepo,
        // A seek the engine has not applied yet already shows.
        position: _sought ?? s.position,
        frames: s.frames,
        sampleRate: _rate,
        endMode: s.endMode.toRepo,
        level: s.level,
        pan: s.pan,
        outputMask: s.outputMask,
        lastEnd: s.lastEnd.toRepo,
        endCount: s.endCount,
      ),
    );
    // A token the engine has not applied yet (still in its command ring) must
    // survive this read, so prune by age, not by what the engine reports:
    // the engine holds at most four buffers, all among the newest tokens.
    _tokens.removeWhere(
      (token, _) =>
          token < _nextToken - _tokenWindow &&
          token != s.item &&
          token != s.nextItem,
    );
    _bytes.removeWhere((token, _) => !_tokens.containsKey(token));
    _schedulePoll();
  }

  /// After a configure or reopen: the settings come back, a file the
  /// configure freed is decoded again at the new rate (stopped), and a
  /// performer whose backing was playing is told. A load in progress goes on
  /// instead: it decodes again itself, and its file is the one wanted now.
  void _restarted(BackingState s) {
    final wasPlaying = _state.playing;
    final loaded = _handed ?? _state.loaded;
    final staged = _state.staged;
    _engine
      ..setBackingEnd(_end.toEngine)
      ..setBackingLevel(_level)
      ..setBackingPan(_pan)
      ..setBackingOutput(_output)
      ..setClickPan(_clickPan);
    if (wasPlaying) _notices.add(BackingNotice.interfaceChanged);
    final kept = s.item >= 0 && _tokens.containsKey(s.item);
    _emit(_state.copyWith(transport: BackingTransport.stopped, position: 0));
    if (!kept && loaded != null && _state.loading == null) {
      final reload = _reload = load(loaded);
      unawaited(
        reload.whenComplete(() {
          if (identical(_reload, reload)) _reload = null;
        }),
      );
    }
    if (s.nextItem < 0 && staged != null) unawaited(stageNext(staged));
    refresh();
  }

  void _schedulePoll() {
    final busy = _state.playing || _state.loading != null || _settling > 0;
    if (busy && _poll == null) {
      _poll = Timer.periodic(_pollInterval, (_) {
        if (_settling > 0) _settling--;
        refresh();
      });
    } else if (!busy && _poll != null) {
      _poll!.cancel();
      _poll = null;
    }
  }

  void _emit(BackingPlayerState next) {
    if (_disposed || next == _state) return;
    _state = next;
    _states.add(next);
  }

  /// Stops polling and closes the streams; a load in progress frees its
  /// result when it finishes. What the engine holds stays the engine's.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _loadGeneration++;
    _stageGeneration++;
    _poll?.cancel();
    _poll = null;
    await Future.wait([_states.close(), _failures.close(), _notices.close()]);
  }
}
