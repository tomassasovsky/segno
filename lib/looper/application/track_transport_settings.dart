import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart' show TrackStop;
import 'package:settings_repository/settings_repository.dart';

/// How a stopped track starts again (SEG-201).
enum TrackStart {
  /// At once, in phase with the loop.
  immediate,

  /// On the loop's next top, from the track's own beginning.
  aligned,
}

/// What STOP does to the selected track in Tracks mode (SEG-201).
enum StopInTracks {
  /// Mutes it, so it runs on in silence.
  mute,

  /// Stops it.
  stop,
}

/// How tracks start and stop: the console's own preferences, not Session
/// state, so loading a Session keeps them.
class TrackTransport extends Equatable {
  /// Creates a set of preferences.
  const new({
    this.start = TrackStart.immediate,
    this.stop = TrackStop.now,
    this.stopInTracks = StopInTracks.mute,
  });

  /// How a stopped track starts again.
  final TrackStart start;

  /// When a track that is stopped falls silent.
  final TrackStop stop;

  /// What STOP does in Tracks mode.
  final StopInTracks stopInTracks;

  /// Returns a copy with the given fields replaced.
  TrackTransport copyWith({
    TrackStart? start,
    TrackStop? stop,
    StopInTracks? stopInTracks,
  }) => TrackTransport(
    start: start ?? this.start,
    stop: stop ?? this.stop,
    stopInTracks: stopInTracks ?? this.stopInTracks,
  );

  @override
  List<Object?> get props => [start, stop, stopInTracks];
}

/// Owns [TrackTransport] for the Loop page and for every control that starts
/// or stops a track: one live value, written through, with a failed write
/// restoring the previous value.
class TrackTransportSettings {
  /// Creates the owner over [_settings].
  new({required this._settings});

  final SettingsRepository _settings;
  final _changes = StreamController<TrackTransport>.broadcast(sync: true);
  TrackTransport _live = const TrackTransport();
  bool _closed = false;

  /// The current preferences: the stored ones once [load] has run, else the
  /// defaults.
  TrackTransport get live => _live;

  /// Every change of [live], including a restore after a failed write.
  Stream<TrackTransport> get changes => _changes.stream;

  /// Reads the stored preferences once. A name this build does not know
  /// reads as the default.
  Future<void> load() async {
    const defaults = TrackTransport();
    final start = await _settings.loadTrackStart();
    final stop = await _settings.loadTrackStop();
    final stopInTracks = await _settings.loadStopInTracks();
    _set(
      TrackTransport(
        start: TrackStart.values.asNameMap()[start] ?? defaults.start,
        stop: TrackStop.values.asNameMap()[stop] ?? defaults.stop,
        stopInTracks:
            StopInTracks.values.asNameMap()[stopInTracks] ??
            defaults.stopInTracks,
      ),
    );
  }

  /// Sets how a stopped track starts. Completes false, with the previous
  /// value restored, when the write fails; so do the two below.
  Future<bool> setStart(TrackStart start) => _write(
    start,
    read: (live) => live.start,
    apply: (live, value) => live.copyWith(start: value),
    save: () => _settings.saveTrackStart(start.name),
  );

  /// Sets when a track that is stopped falls silent.
  Future<bool> setStop(TrackStop stop) => _write(
    stop,
    read: (live) => live.stop,
    apply: (live, value) => live.copyWith(stop: value),
    save: () => _settings.saveTrackStop(stop.name),
  );

  /// Sets what STOP does in Tracks mode.
  Future<bool> setStopInTracks(StopInTracks stopInTracks) => _write(
    stopInTracks,
    read: (live) => live.stopInTracks,
    apply: (live, value) => live.copyWith(stopInTracks: value),
    save: () => _settings.saveStopInTracks(stopInTracks.name),
  );

  Future<bool> _write<T>(
    T value, {
    required T Function(TrackTransport live) read,
    required TrackTransport Function(TrackTransport live, T value) apply,
    required Future<void> Function() save,
  }) async {
    if (_closed) return false;
    final previous = read(_live);
    if (value == previous) return true;
    _set(apply(_live, value));
    try {
      await save();
      return true;
    } on Object {
      // Only undo our own value: a later write, of this one or another, stays.
      if (read(_live) == value) _set(apply(_live, previous));
      return false;
    }
  }

  void _set(TrackTransport next) {
    if (_closed || next == _live) return;
    _live = next;
    _changes.add(next);
  }

  /// Stops publishing changes.
  Future<void> close() {
    _closed = true;
    return _changes.close();
  }
}
