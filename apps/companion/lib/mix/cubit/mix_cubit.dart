import 'dart:async';
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'mix_state.dart';

/// The levels, the pans and the mutes of the console's tracks.
class MixCubit extends Cubit<MixState> {
  new({required this._console}) : super(MixState(clock: _console.clock)) {
    _hearing.addAll([
      _console.watchValue<RigInfo>(StateKeys.rig).listen((_) {
        _hearTracks();
        _show();
      }),
      _console.inputs.listen((ids) {
        _hearInputs(ids);
        _show();
      }),
      _console.clock.changes.listen((_) => _show()),
    ]);
    _show();
  }

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];
  final List<StreamSubscription<void>> _tracks = [];
  final Map<int, StreamSubscription<void>> _inputValues = {};

  /// The fingers that are down.
  final Map<int, ControlHold> _levels = {};
  final Map<int, ControlHold> _pans = {};

  int get _trackCount =>
      _console.value<RigInfo>(StateKeys.rig)?.trackCount ?? 0;

  TrackInfo? _track(int channel) => _console.value(StateKeys.track(channel));

  void _hearTracks() {
    for (var channel = _tracks.length; channel < _trackCount; channel++) {
      _tracks.add(
        _console
            .watchValue<TrackInfo>(StateKeys.track(channel))
            .listen((_) => _show()),
      );
    }
  }

  void _hearInputs(List<int> ids) {
    for (final id in _inputValues.keys.toSet().difference(ids.toSet())) {
      unawaited(_inputValues.remove(id)?.cancel());
    }
    for (final id in ids) {
      _inputValues[id] ??= _console
          .watchValue<InputInfo>(StateKeys.input(id))
          .listen((_) => _show());
    }
  }

  // Read as a whole each time: the values of one patch are told one by one,
  // and all of them are there with the first.
  void _show() {
    if (isClosed) return;
    emit(
      MixState(
        clock: _console.clock,
        tracks: [
          for (var channel = 0; channel < _trackCount; channel++)
            if (_track(channel) case final track?) _mixTrack(channel, track),
        ],
      ),
    );
  }

  MixTrack _mixTrack(int channel, TrackInfo track) => MixTrack(
    name: track.name,
    status: switch (track.state) {
      TrackState.empty => MixTrackStatus.empty,
      TrackState.recording ||
      TrackState.overdubbing => MixTrackStatus.recording,
      TrackState.playing || TrackState.stopped =>
        _isMutedByPlayer(track) ? MixTrackStatus.muted : MixTrackStatus.on,
    },
    gain: track.gain,
    pan: track.pan,
    isSilent: track.muted,
    inputs: [
      for (final id in track.inputs)
        // The right side of a pair has no value of its own.
        ?_console.value<InputInfo>(StateKeys.input(id))?.name,
    ],
    looks: track.looks,
    loop: _console.clock.track(channel),
    picture: _console.clock.picture(channel),
  );

  /// Stop silences the tracks too, and Play brings those back.
  static bool _isMutedByPlayer(TrackInfo track) => track.muted && !track.parked;

  /// A finger touches the fader of the track at [channel].
  void holdLevel(int channel) {
    final track = _track(channel);
    if (track == null) return;
    _levels[channel] = _console.hold(
      back: SetTrackLevel(channel: channel, gain: track.gain),
    );
  }

  /// The finger has the fader at [travel], 0 to 1.
  void turnLevel(int channel, double travel) => _levels[channel]?.turn(
    SetTrackLevel(channel: channel, gain: mixerGainAt(travel)),
  );

  void releaseLevel(int channel) => _release(_levels.remove(channel));

  /// A finger touches the pan of the track at [channel].
  void holdPan(int channel) {
    final track = _track(channel);
    if (track == null) return;
    _pans[channel] = _console.hold(
      back: SetTrackPan(channel: channel, pan: track.pan),
    );
  }

  /// The finger has the pan at [pan], -1 to 1.
  void turnPan(int channel, double pan) =>
      _pans[channel]?.turn(SetTrackPan(channel: channel, pan: pan));

  void releasePan(int channel) => _release(_pans.remove(channel));

  void _release(ControlHold? hold) => unawaited(hold?.release());

  /// Mutes the track at [channel], or brings it in.
  void toggleMute(int channel) {
    final track = _track(channel);
    if (track == null || !_mixTrack(channel, track).canToggle) return;
    final muted = _isMutedByPlayer(track);
    final to = SetTrackMute(channel: channel, muted: !muted);
    unawaited(
      track.parked
          // It stands still now. Taking the mute back would let it sound
          // while the music is stopped, so it is no step to undo.
          ? _console.send(to)
          : _console.edit(
              to,
              back: SetTrackMute(channel: channel, muted: muted),
            ),
    );
  }

  @override
  Future<void> close() async {
    // A finger may still be down when the page goes away.
    [..._levels.values, ..._pans.values].forEach(_release);
    await Future.wait([
      for (final heard in [..._hearing, ..._tracks, ..._inputValues.values])
        heard.cancel(),
    ]);
    await super.close();
  }
}
