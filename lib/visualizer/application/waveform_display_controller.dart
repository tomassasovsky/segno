import 'dart:async';
import 'dart:typed_data';

import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/power_off/power_step.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/visualizer/application/readout_levels.dart';

/// Presentation facts supplied by the main screen, independent of its Cubits.
class WaveformDisplayContext extends Equatable {
  /// Creates a readout context for the selected track.
  const new({
    required this.cursor,
    required this.name,
    required this.defaultName,
    required this.mode,
    required this.bank,
    required this.goodbye,
    this.savingStep,
    this.savingProgress = 0,
    this.brightness = 1,
    this.dimmed = false,
    this.visibleArea = (left: 0, top: 0, right: 0, bottom: 0),
    this.highContrast = false,
    this.names = const [],
    this.defaultNames = const [],
    this.views = const ReadoutViews(),
    this.tuner,
    this.pedals,
    this.inputNames = const {},
    this.outputNames = const {},
  });

  /// Selected track channel.
  final int cursor;

  /// Stored selected-track name.
  final String name;

  /// Whether the second screen should localize the default track name.
  final bool defaultName;

  /// Current pedal function token.
  final String mode;

  /// Visible pedal bank.
  final int bank;

  /// Current power face.
  final ReadoutGoodbye goodbye;

  /// The save's current step while [goodbye] is saving.
  final PowerStep? savingStep;

  /// The share of the save's steps finished, `0..1`.
  final double savingProgress;

  /// The software dim over the second screen's window (`1` = none).
  final double brightness;

  /// The console is idle-dimmed.
  final bool dimmed;

  /// What the metal covers of the second screen's panel.
  final ReadoutVisibleArea visibleArea;

  /// Whether the high-contrast colours are on.
  final bool highContrast;

  /// Every track's stored name, by channel (SEG-237).
  final List<String> names;

  /// Whether each of [names] is the track's default identity.
  final List<bool> defaultNames;

  /// The readout's views and the one it starts on.
  final ReadoutViews views;

  /// The tuner's reading while the foot mode is Tuner.
  final ReadoutTuner? tuner;

  /// What each pedal does in the foot mode that is on.
  final ReadoutPedals? pedals;

  /// Each input's given name, by channel.
  final Map<int, String> inputNames;

  /// Each output pair's given name, by pair.
  final Map<int, String> outputNames;

  @override
  List<Object?> get props => [
    cursor,
    name,
    defaultName,
    mode,
    bank,
    goodbye,
    savingStep,
    savingProgress,
    brightness,
    dimmed,
    visibleArea,
    highContrast,
    names,
    defaultNames,
    views,
    tuner,
    pedals,
    inputNames,
    outputNames,
  ];
}

/// Owns second-window lifecycle and delivery, independently of widget rebuilds.
/// Waveform frames follow the looper state and the playheads, at most one per
/// [_frame]; a trailing gate sends the latest change. Readout retries use a
/// timer without resampling playheads.
class WaveformDisplayController {
  /// Connects the live repository to the Track display in [_window].
  /// Await [close] before handing [_window] to another controller.
  new({
    required this._repository,
    required this._window,
    required this._context,
    required this._log,
  }) {
    _windowReady = _window.windowReady.listen((_) => _onWindowReady());
  }

  static const _frame = Duration(milliseconds: 33);
  final LooperRepository _repository;
  final ReadoutRepository _window;
  final LogSink _log;
  late final StreamSubscription<void> _windowReady;
  final _openFailures = StreamController<void>.broadcast();
  WaveformDisplayContext _context;
  StreamSubscription<LooperState>? _states;
  StreamSubscription<Playhead>? _playheads;
  Timer? _readoutTimer;
  Timer? _frameGate;

  /// A change arrived while the gate was closed; the gate sends it.
  bool _framePending = false;

  /// Counts the frames sent, so a failed one retries only while it is the
  /// latest.
  int _frameCount = 0;

  /// The playhead position the latest frame carried.
  double? _sentProgress;

  /// The selected take's capture the latest frame carried (#1936).
  TakeCapture? _sentCapture;
  PerformanceReadout? _lastReadout;
  final _levels = ReadoutLevelsMeter();
  int _readoutRevision = 0;
  int _intent = 0;
  int _handledIntent = 0;
  int _delivery = 0;
  bool _started = false;
  bool _ready = false;
  bool _enabled = false;
  bool _running = false;
  bool _closed = false;
  Future<void>? _transition;
  Future<void>? _closing;

  /// Opening failures; the controller never presents UI itself.
  Stream<void> get openFailures => _openFailures.stream;

  /// Begins after the persisted preference has been read.
  void start({required bool enabled}) {
    if (_closed || _started) return;
    _started = true;
    _window.setHighContrast(on: _context.highContrast);
    setEnabled(enabled: enabled);
    _ready = true;
    _requestTransition();
  }

  /// Updates desired state or retries an unsuccessful opening.
  void setEnabled({required bool enabled}) {
    if (_closed) return;
    _enabled = enabled;
    _intent++;
    if (!enabled) _stopDelivery();
    if (_ready) _requestTransition();
  }

  void _requestTransition() {
    if (_transition != null || _closed) return;
    _transition = _syncWindow()
        .catchError((Object error, StackTrace stack) {
          _log.error(
            'waveform window transition failed',
            error: error,
            stack: stack,
          );
        })
        .whenComplete(() {
          _transition = null;
          if (!_closed && _handledIntent != _intent) _requestTransition();
        });
  }

  Future<void> _syncWindow() async {
    while (!_closed) {
      final intent = _intent;
      try {
        if (!_enabled) {
          await _window.close();
        } else {
          var opened = false;
          try {
            opened = await _window.open();
          } on Object {
            // Platform failure uses the same explicit retry as no readiness.
          }
          if (_closed || intent != _intent) {
            await _window.close();
          } else if (!opened) {
            _openFailures.add(null);
          } else {
            _startDelivery();
          }
        }
      } finally {
        // A failed platform operation consumes only the intent it attempted.
        // A newer request may retry; this one must not retry itself forever.
        _handledIntent = intent;
      }
      if (intent == _intent) return;
    }
  }

  void _startDelivery() {
    if (_running) return;
    _running = true;
    _states = _repository.looperState.listen((_) => _requestFrame());
    // Only the selected track's playhead is drawn there; another track
    // moving changes nothing on that screen.
    _playheads = _repository.playheads.listen((playhead) {
      final cursor = _context.cursor;
      if (playhead.track(cursor) != _sentProgress ||
          playhead.capture(cursor) != _sentCapture) {
        _requestFrame();
      }
    });
    _readoutTimer = Timer.periodic(_frame, (_) => _pushReadout());
    _onWindowReady();
  }

  /// Replaces presentation facts without touching the audio engine.
  void updateContext(WaveformDisplayContext context) {
    if (_closed || context == _context) return;
    final selectionChanged =
        context.cursor != _context.cursor || context.name != _context.name;
    // Sent while the readout is off too: calibration is drawn there.
    if (_started && context.highContrast != _context.highContrast) {
      _window.setHighContrast(on: context.highContrast);
    }
    _context = context;
    if (_running && selectionChanged) _requestFrame();
  }

  void _onWindowReady() {
    if (!_running || _closed) return;
    _lastReadout = null;
    _readoutRevision++;
    _requestFrame();
  }

  void _requestFrame() {
    if (!_running || _closed) return;
    if (_frameGate != null) {
      _framePending = true;
      return;
    }
    _sendFrame();
  }

  void _sendFrame() {
    final delivery = _delivery;
    final cursor = _context.cursor;
    final name = _context.name;
    final frame = ++_frameCount;
    _framePending = false;
    _armFrameGate();
    final selected = _trackAt(_repository.lastState, cursor) ?? const Track();
    final samples = selected.hasContent
        ? _repository.readTrackWaveform(cursor)
        : Float32List(0);
    // A recording take has no shape to play over yet (#1936).
    final progress = selected.state == TrackState.recording
        ? 0.0
        : _repository.playhead.track(cursor);
    _sentProgress = progress;
    _sentCapture = _repository.playhead.capture(cursor);
    unawaited(
      _window.pushWaveform(samples, progress, name).catchError((Object _) {
        if (!_running ||
            _closed ||
            delivery != _delivery ||
            cursor != _context.cursor ||
            name != _context.name ||
            frame != _frameCount) {
          return;
        }
        _framePending = true;
        _armFrameGate();
      }),
    );
  }

  void _armFrameGate() {
    _frameGate ??= Timer(_frame, () {
      _frameGate = null;
      if (_framePending && _running && !_closed) _sendFrame();
    });
  }

  void _pushReadout() {
    if (!_running || _closed) return;
    final state = _repository.lastState;
    final readout = _readoutOf(state, _captureCount(state));
    // Built every tick and sent only when it changed. With only Selected
    // track on that is a few a bar. With Tracks, Time or Levels turned on in
    // the setup, each track's progress (to the hundredth) and the meters
    // change nearly every tick, so it is sent nearly every tick, whichever
    // view the readout shows.
    if (readout == _lastReadout) return;
    final revision = ++_readoutRevision;
    _lastReadout = readout;
    unawaited(
      _window.pushReadout(readout).catchError((Object _) {
        if (!_closed && _readoutRevision == revision) _lastReadout = null;
      }),
    );
  }

  void _stopDelivery() {
    _running = false;
    _delivery++;
    _readoutRevision++;
    _readoutTimer?.cancel();
    _readoutTimer = null;
    _frameGate?.cancel();
    _frameGate = null;
    unawaited(_states?.cancel());
    _states = null;
    unawaited(_playheads?.cancel());
    _playheads = null;
    _framePending = false;
    _sentProgress = null;
    _sentCapture = null;
    _lastReadout = null;
  }

  /// Retires delivery before awaiting an opening already in progress.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _stopDelivery();
    unawaited(_windowReady.cancel());
    try {
      await _transition;
    } finally {
      try {
        await _window.close();
      } finally {
        await _openFailures.close();
      }
    }
  }

  static Track? _trackAt(LooperState state, int channel) {
    for (final track in state.tracks) {
      if (track.channel == channel) return track;
    }
    return null;
  }

  /// The selected take's count while it records (#1936), else nothing.
  CaptureCount _captureCount(LooperState looper) {
    final track = _trackAt(looper, _context.cursor);
    if (track == null || track.state != TrackState.recording) {
      return kNoCaptureCount;
    }
    final sampleRate = looper.status.sampleRate;
    final playhead = _repository.playhead;
    return captureCountOf(
      playhead.capture(_context.cursor),
      framesPerBar: looper.transport.framesPerBar(sampleRate),
      sampleRate: sampleRate,
      estimateFramesPerBar: estimateFramesPerBar(
        playhead.tempoEstimateOf(_context.cursor),
        looper.transport.tsNum,
        sampleRate,
      ),
    );
  }

  PerformanceReadout _readoutOf(LooperState looper, CaptureCount count) {
    final transport = looper.transport;
    final playhead = _repository.playhead;
    final now = _soundingSection(looper);
    final next = looper.songWaitingSection;
    final nowBeats = now == null ? 0 : _beatsOf(looper, now);
    final nowAt = now == null ? 0.0 : playhead.track(now.channel);
    final track = _trackAt(looper, _context.cursor);
    // Where each loop is and the beat move every frame; they ride the wire
    // only while a view that draws them is on, so the readout of the
    // selected track alone stays still while a loop plays.
    final shown = _context.views.shown;
    final places = shown.contains(ReadoutView.tracks);
    final time = shown.contains(ReadoutView.time);
    final levels = shown.contains(ReadoutView.levels);
    return PerformanceReadout(
      selected: track == null
          ? null
          : ReadoutTrack(
              channel: track.channel,
              name: _context.name,
              defaultName: _context.defaultName,
              state: track.state.name,
              muted: track.muted,
              primary: track.channel == transport.primaryTrack,
              bars: _barsOf(looper, track),
              beats: _beatsOf(looper, track),
              captureBar: count.bar,
              captureOfBars: count.ofBars,
              captureSeconds: count.seconds,
              captureApproxBars: count.approxBars,
              wait: track.wait?.name ?? '',
            ),
      tsNum: transport.tsNum,
      mode: _context.mode,
      activeBank: _context.bank,
      goodbye: _context.goodbye,
      // The wire carries each by its name.
      savingStep: switch (_context.savingStep) {
        null => null,
        final step => ReadoutSavingStep.values.byName(step.name),
      },
      savingProgress: _context.savingProgress,
      brightness: _context.brightness,
      dimmed: _context.dimmed,
      visibleArea: _context.visibleArea,
      tracks: [
        for (final track in looper.tracks)
          ReadoutTrack(
            channel: track.channel,
            name: _nameOf(track.channel),
            defaultName: _defaultNameOf(track.channel),
            state: track.state.name,
            muted: track.muted,
            primary: track.channel == transport.primaryTrack,
            bars: _barsOf(looper, track),
            beats: _beatsOf(looper, track),
            progress: places ? _hundredths(playhead.track(track.channel)) : 0,
            wait: track.wait?.name ?? '',
          ),
      ],
      beat: time ? transport.currentBeat : 0,
      loopBar: time
          ? _barIn(transport.loopBeats, transport.tsNum, playhead.loop)
          : 0,
      loopBars: transport.loopBars,
      loopBeats: transport.loopBeats,
      countInBeatsLeft: transport.countingIn ? transport.countInBeatsLeft : 0,
      song: transport.looperMode == LooperMode.song,
      songNow: now?.channel ?? -1,
      songNext: next ?? -1,
      songBarsLeft: nowBeats > 0
          ? (nowBeats / transport.tsNum).ceil() -
                _barIn(nowBeats, transport.tsNum, nowAt) +
                1
          : 0,
      songBeatsLeft: next == null || now == null
          ? 0
          : ((1 - nowAt) * nowBeats).ceil(),
      waitBeatsLeft: switch (track?.wait) {
        TrackWait.start when transport.tempoBpm > 0 =>
          ((1 - playhead.loop) * transport.loopBeats).ceil(),
        TrackWait.end => _repository.beatsToPassEnd(track!.channel),
        _ => 0,
      },
      views: _context.views,
      tuner: _context.tuner,
      pedals: _context.pedals,
      // The meters move every poll: they ride the wire only while Levels
      // is on.
      levels: levels
          ? _levels.read(
              _repository.meters,
              inputNames: _context.inputNames,
              outputNames: _context.outputNames,
            )
          : null,
    );
  }

  String _nameOf(int channel) =>
      channel < _context.names.length ? _context.names[channel] : '';

  bool _defaultNameOf(int channel) =>
      channel < _context.defaultNames.length && _context.defaultNames[channel];

  static int _barsOf(LooperState looper, Track track) =>
      track.wholeBars(
        transport: looper.transport,
        sampleRate: looper.status.sampleRate,
      ) ??
      0;

  static int _beatsOf(LooperState looper, Track track) =>
      track.wholeBeats(
        transport: looper.transport,
        sampleRate: looper.status.sampleRate,
      ) ??
      0;

  /// The `1`-based bar of [tsNum] beats at [progress] through [beats], or
  /// `0` with no beats.
  static int _barIn(int beats, int tsNum, double progress) => beats <= 0
      ? 0
      : (progress.clamp(0.0, 0.999999) * beats / tsNum).floor() + 1;

  static double _hundredths(double progress) =>
      (progress.clamp(0.0, 1.0) * 100).round() / 100;

  /// The Song section that sounds: the first running section not muted.
  static Track? _soundingSection(LooperState looper) {
    if (looper.transport.looperMode != LooperMode.song) return null;
    for (final track in looper.tracks) {
      if (track.isRunning && !track.muted) return track;
    }
    return null;
  }
}
