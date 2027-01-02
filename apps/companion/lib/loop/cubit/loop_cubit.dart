import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/sounds/cubit/switches.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'loop_state.dart';

/// Sets how loops record and play, for all tracks or for one, and the click
/// that they are recorded to.
class LoopCubit extends Cubit<LoopState> {
  new({required this._console}) : super(const LoopState()) {
    _hear(_console.watchValue<RigInfo>(StateKeys.rig), (rig) {
      _mode = rig?.mode;
      _hearTracks(rig?.trackCount ?? 0);
    });
    _hear(_console.inputs, _hearInputs);
    _hear(
      _console.watchValue<RecordingInfo>(StateKeys.recording),
      (recording) => _recording = recording,
    );
    _hear(
      _console.watchValue<PlaybackInfo>(StateKeys.playback),
      (playback) => _playback = playback,
    );
    _hear(
      _console.watchValue<ClickInfo>(StateKeys.click),
      (click) => _click = click,
    );
    _hear(
      _console.watchValue<ClickPanInfo>(StateKeys.clickPan),
      (info) => _clickPan = info?.pan,
    );
    _hear(
      _console.watchValue<LoopModesInfo>(StateKeys.loopModes),
      (modes) => _modes = modes,
    );
    // Each change of the player is another step to undo.
    _hear(_console.undoDepth, (_) => _changed = null);
    _show();
  }

  /// The taps of one go at the bars are one step to undo: after this long
  /// without another, the go is over.
  static const Duration _stepsRest = Duration(milliseconds: 300);

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];
  final Map<int, StreamSubscription<void>> _hearingTracks = {};
  final Map<int, StreamSubscription<void>> _hearingInputs = {};
  late final Switches _switches = Switches(console: _console);

  int? _channel;
  LooperMode? _mode;
  LoopModesInfo? _modes;
  ModeChanged? _changed;
  final Map<int, TrackInfo> _tracks = {};
  List<int> _inputIds = const [];
  final Map<int, String> _inputs = {};
  RecordingInfo? _recording;
  PlaybackInfo? _playback;
  ClickInfo? _click;
  double? _clickPan;

  /// The last length that was set, by track. All tracks have the key null.
  final Map<int?, int> _setBars = {};

  /// The note that was chosen last, and for what, until the console answers.
  /// How far notes move goes out with it.
  ({int? channel, LoopQuantizeNote note})? _chosenNote;

  /// The finger on a control, and which control that is.
  ControlHold? _hold;
  Object? _held;
  Timer? _rest;

  void _hear<T>(Stream<T> stream, void Function(T value) keep) => _hearing.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  void _hearTracks(int count) {
    for (final channel in [..._hearingTracks.keys.where((at) => at >= count)]) {
      unawaited(_hearingTracks.remove(channel)?.cancel());
      _tracks.remove(channel);
    }
    for (var channel = 0; channel < count; channel++) {
      _hearingTracks[channel] ??= _console
          .watchValue<TrackInfo>(StateKeys.track(channel))
          .listen((track) {
            if (track != null) _tracks[channel] = track;
            _show();
          });
    }
  }

  void _hearInputs(List<int> ids) {
    _inputIds = ids;
    for (final id in _hearingInputs.keys.toSet().difference(ids.toSet())) {
      unawaited(_hearingInputs.remove(id)?.cancel());
      _inputs.remove(id);
    }
    for (final id in ids) {
      _hearingInputs[id] ??= _console
          .watchValue<InputInfo>(StateKeys.input(id))
          .listen((input) {
            if (input != null) _inputs[id] = input.name;
            _show();
          });
    }
  }

  void _show() {
    if (isClosed) return;
    final channel = _hearingTracks.containsKey(_channel) ? _channel : null;
    final bars = LoopState(
      channel: channel,
      recording: _recording,
      mode: _mode,
    ).bars;
    if (bars != null && bars > 0) _setBars[channel] = bars;
    emit(
      LoopState(
        channel: channel,
        tracks: {
          for (final channel in _hearingTracks.keys) channel: ?_tracks[channel],
        },
        inputs: {for (final id in _inputIds) id: ?_inputs[id]},
        recording: _recording,
        playback: _playback,
        click: _click,
        clickPan: _clickPan,
        setBars: _setBars[channel] ?? _setBars[null] ?? LoopState.firstBars,
        mode: _mode,
        modes: _modes,
        changed: _changed,
      ),
    );
  }

  /// Shows the settings of the track at [channel], or those of all tracks.
  void choose(int? channel) {
    released();
    _channel = channel;
    _show();
  }

  /// Switches to [mode]. The player [agreed] to what that does to the loops,
  /// and the console refuses to do more.
  Future<void> setMode(
    LooperMode mode, {
    ModeSwitch agreed = const ModeSwitch(),
  }) async {
    final old = _mode;
    if (old == null || old == mode) return;
    final cleared = [
      for (final channel in agreed.clears) ?_tracks[channel]?.name,
    ];
    released();
    final answer = await _console.edit(
      SetLoopMode(mode, agreed: agreed),
      back: SetLoopMode(old),
    );
    if (answer.status != ResultStatus.ok) return;
    _changed = ModeChanged(
      mode,
      stopped: agreed.stops,
      cleared: cleared,
      canUndo: answer.undo != null,
    );
    _show();
  }

  /// Lets the others take their timing from the track at [channel]. Loops that
  /// play stop for it only when the player agreed that it [stops] them.
  void setSource(int channel, {bool stops = false}) {
    final modes = _modes;
    if (modes == null || modes.source == channel) return;
    final to = SetTimingSource(channel, stops: stops);
    if (modes.source case final old?) {
      _edit(to, back: SetTimingSource(old));
    } else {
      // The one before is empty now, so there is none to go back to.
      released();
      unawaited(_console.send(to));
    }
  }

  /// Lets the track at [channel] always play in Band, or take turns.
  void switchRhythm(int channel) => unawaited(
    _switches.turn(
      (on) => SetRhythmTrack(channel: channel, rhythm: on),
      now: _modes?.rhythm.contains(channel),
    ),
  );

  /// Takes the last change back.
  void undo() => unawaited(_console.undo());

  /// Sets when a new take starts.
  void setTiming(RecordTiming timing) {
    final old = state.timing;
    if (old == null || old == timing) return;
    _edit(
      _timing(state.channel, timing),
      back: _timing(state.channel, _ownOr(_recording?.ownTimings, old)),
    );
  }

  static Command _timing(int? channel, RecordTiming? timing) => channel == null
      ? SetRecordTiming(timing!)
      : SetTrackTiming(channel: channel, timing: timing);

  /// What puts back the value of the chosen track, which is none when it has
  /// none of its own in [own]. For all tracks it is the one [now].
  T? _ownOr<T>(Map<int, T>? own, T now) =>
      state.channel == null ? now : own?[state.channel];

  /// Lets recordings start on the first sound, or on the press.
  void setOnSound({required bool onSound}) {
    final old = _recording;
    if (old == null || old.onSound == onSound) return;
    _setTakeStart(old, countIn: onSound ? 0 : old.countIn, onSound: onSound);
  }

  /// Counts [bars] before a recording, which then starts after them.
  void setCountIn(int bars) {
    final old = _recording;
    if (old == null || old.countIn == bars) return;
    _setTakeStart(old, countIn: bars, onSound: false);
  }

  void _setTakeStart(
    RecordingInfo old, {
    required int countIn,
    required bool onSound,
  }) => _edit(
    SetTakeStart(countIn: countIn, onSound: onSound),
    back: SetTakeStart(countIn: old.countIn, onSound: old.onSound),
  );

  /// Lets the press that ends a first loop go on to overdub, or play the loop.
  void setOverdubs({required bool overdubs}) {
    final old = _recording?.overdubs;
    if (old == null || old == overdubs) return;
    _edit(
      SetSecondPress(overdubs: overdubs),
      back: SetSecondPress(overdubs: old),
    );
  }

  /// Gives a first loop a length, the last one that it had, or none.
  void setHasLength({required bool hasLength}) {
    final old = state.bars;
    if (old == null || old > 0 == hasLength || state.isLengthShared) return;
    final channel = state.channel;
    _edit(
      SetLoopLength(channel: channel, bars: hasLength ? state.setBars : 0),
      back: SetLoopLength(
        channel: channel,
        bars: _ownOr(_recording?.ownBars, old),
      ),
    );
  }

  /// Makes a first loop [by] bars longer.
  void stepBars(int by) {
    final old = state.bars;
    if (old == null || old == 0 || state.isLengthShared) return;
    final bars = old + by;
    if (bars < 1 || bars > LoopState.mostBars) return;
    if (_hold?.ended ?? false) released();
    final channel = state.channel;
    _turn(
      SetLoopLength(channel: channel, bars: bars),
      back: SetLoopLength(
        channel: channel,
        bars: _ownOr(_recording?.ownBars, old),
      ),
      isTaps: true,
    );
    _rest = Timer(_stepsRest, released);
  }

  /// The finger turns how much older layers fade to [percent].
  void turnFade(int percent) {
    final old = state.fade;
    if (old == null) return;
    final channel = state.channel;
    _turn(
      SetLayerFade(channel: channel, percent: percent),
      back: SetLayerFade(
        channel: channel,
        percent: _ownOr(_recording?.ownFades, old),
      ),
    );
  }

  /// Sets how a stopped track starts again.
  void setTrackStart(TrackStart start) =>
      _choose(start, now: _playback?.start, SetTrackStart.new);

  /// Sets when a track that is stopped falls silent.
  void setTrackStop(TrackStop stop) =>
      _choose(stop, now: _playback?.stop, SetTrackStop.new);

  /// Sets what STOP does to the selected track in Tracks mode.
  void setStopInTracks(StopInTracks stop) =>
      _choose(stop, now: _playback?.stopInTracks, SetStopInTracks.new);

  void _choose<T>(T to, Command Function(T value) command, {required T? now}) {
    if (now == null || now == to) return;
    _edit(command(to), back: command(now));
  }

  /// Lets loops play once to their end, or again and again.
  void setOnce({required bool once}) => _chooseFor(
    once,
    now: state.once,
    own: _playback?.ownOnce,
    (channel, once) => SetPlaysOnce(channel: channel, once: once),
  );

  /// Lets loops follow the tempo when it changes, or keep their speed.
  void setFollows({required bool follows}) => _chooseFor(
    follows,
    now: state.follows,
    own: _playback?.ownFollows,
    (channel, follows) => SetFollowsTempo(channel: channel, follows: follows),
  );

  /// Sets what the pitch does of loops that follow the tempo.
  void setPitch(PitchMode pitch) {
    if (!(state.follows ?? false)) return;
    _chooseFor(
      pitch,
      now: state.pitch,
      own: _playback?.ownPitches,
      (channel, pitch) => SetPitchMode(channel: channel, pitch: pitch),
    );
  }

  /// Moves the notes of loops to the nearest [note].
  void setQuantizeNote(LoopQuantizeNote note) {
    final now = state.quantize;
    if (now == null || now.note == note) return;
    if (_playback?.missingBeat != null) return;
    unawaited(_moveTo(note, now));
  }

  Future<void> _moveTo(LoopQuantizeNote note, LoopQuantize now) async {
    final channel = state.channel;
    released();
    final chosen = _chosenNote = (channel: channel, note: note);
    await _console.edit(
      _quantize(channel, LoopQuantize(note, amount: now.amount)),
      back: _quantize(channel, _ownOr(_playback?.ownQuantizes, now)),
    );
    if (_chosenNote == chosen) _chosenNote = null;
  }

  /// The finger turns how far those notes move to [amount], in percent.
  void turnQuantize(int amount) {
    final now = state.quantize;
    if (now == null || _playback?.missingBeat != null) return;
    final channel = state.channel;
    final chosen = _chosenNote;
    final note = chosen?.channel == channel ? chosen?.note : null;
    _turn(
      _quantize(channel, LoopQuantize(note ?? now.note, amount: amount)),
      back: _quantize(
        channel,
        note == null
            ? _ownOr(_playback?.ownQuantizes, now)
            : LoopQuantize(note, amount: now.amount),
      ),
    );
  }

  static Command _quantize(int? channel, LoopQuantize? quantize) =>
      SetQuantize(channel: channel, quantize: quantize);

  /// Sets what all tracks or the chosen one have [now] to the value [to].
  void _chooseFor<T extends Object>(
    T to,
    Command Function(int? channel, T? value) command, {
    required T? now,
    required Map<int, T>? own,
  }) {
    if (now == null || now == to) return;
    final channel = state.channel;
    _edit(command(channel, to), back: command(channel, _ownOr(own, now)));
  }

  /// Lets the chosen track do as all tracks do.
  void useDefault(LoopSetting setting) {
    final LoopState(:channel, :recording, :playback) = state;
    if (channel == null || !state.hasOwn(setting, channel)) return;
    switch (setting) {
      case LoopSetting.timing:
        _edit(
          SetTrackTiming(channel: channel, timing: null),
          back: SetTrackTiming(
            channel: channel,
            timing: recording?.ownTimings[channel],
          ),
        );
      case LoopSetting.length:
        _edit(
          SetLoopLength(channel: channel, bars: null),
          back: SetLoopLength(
            channel: channel,
            bars: recording?.ownBars[channel],
          ),
        );
      case LoopSetting.layers:
        _edit(
          SetLayerFade(channel: channel, percent: null),
          back: SetLayerFade(
            channel: channel,
            percent: recording?.ownFades[channel],
          ),
        );
      case LoopSetting.once:
        _edit(
          SetPlaysOnce(channel: channel, once: null),
          back: SetPlaysOnce(
            channel: channel,
            once: playback?.ownOnce[channel],
          ),
        );
      case LoopSetting.tempo:
        _edit(
          SetFollowsTempo(channel: channel, follows: null),
          back: SetFollowsTempo(
            channel: channel,
            follows: playback?.ownFollows[channel],
          ),
        );
      case LoopSetting.pitch:
        _edit(
          SetPitchMode(channel: channel, pitch: null),
          back: SetPitchMode(
            channel: channel,
            pitch: playback?.ownPitches[channel],
          ),
        );
      case LoopSetting.quantize:
        _edit(
          _quantize(channel, null),
          back: _quantize(channel, playback?.ownQuantizes[channel]),
        );
    }
  }

  /// Lets the chosen track record [input], or no longer.
  void switchRecords(int input) {
    final channel = state.channel;
    if (channel == null) return;
    unawaited(
      _switches.turn(
        (on) => SetInputRecords(input: input, channel: channel, on: on),
        now: state.track?.inputs.contains(input),
      ),
    );
  }

  /// Sets when the click is heard.
  void setClickMode(ClickMode mode) {
    final old = _click?.mode;
    if (old == null || old == mode) return;
    _edit(SetClickMode(mode), back: SetClickMode(old));
  }

  /// The finger turns the level of the click to [gain].
  void turnClickLevel(double gain) {
    if (_click case ClickInfo(gain: final old)) {
      _turn(SetClickLevel(gain), back: SetClickLevel(old));
    }
  }

  /// The finger turns the click to [pan].
  void turnClickPan(double pan) {
    if (_clickPan case final old?) {
      _turn(SetClickPan(pan), back: SetClickPan(old));
    }
  }

  void _edit(Command command, {required Command back}) {
    // What was turned before is a step of its own.
    released();
    unawaited(_console.edit(command, back: back));
  }

  void _turn(Command to, {required Command back, bool isTaps = false}) {
    if (_held != to.control) released();
    _rest?.cancel();
    _held = to.control;
    (_hold ??= _console.hold(back: back, isTaps: isTaps)).turn(to);
  }

  /// The finger leaves what it turned.
  void released() {
    _rest?.cancel();
    unawaited(_hold?.release());
    _hold = null;
    _held = null;
  }

  @override
  Future<void> close() async {
    released();
    await Future.wait([
      for (final heard in [
        ..._hearing,
        ..._hearingTracks.values,
        ..._hearingInputs.values,
      ])
        heard.cancel(),
    ]);
    await super.close();
  }
}
