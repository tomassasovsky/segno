import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/looper/model/stored_track_name.dart';
import 'package:settings_repository/settings_repository.dart';

part 'tracks_state.dart';

/// Tracks-view PREFERENCES: the persisted per-track display names.
///
/// The track cursor and active bank are NOT here — they are control state,
/// owned (once, for every surface) by `ControlOverlayCubit`; the record/mute
/// mode likewise. This cubit holds only what the tracks view persists about
/// its own presentation.
class TracksCubit({
  required final SettingsRepository _settings,
  int trackCount = TracksState.tracksPerBank * TracksState.bankCountMax,
}) extends Cubit<TracksState> {
  /// Creates a [TracksCubit] for [trackCount] tracks.
  this
    : super(
        TracksState(names: List.generate(trackCount, storedDefaultTrackName)),
      );

  Future<void>? _loadFuture;
  int _loadGeneration = 0;

  /// Restores the persisted view state: track names and whether the lane-cache
  /// indicators are wanted.
  Future<void> load() => _loadFuture ??= _restore();

  Future<void> _restore() async {
    final generation = ++_loadGeneration;
    final names = [...state.names];
    for (var i = 0; i < names.length; i++) {
      final saved = await _settings.loadTrackName(i);
      if (saved != null && saved.isNotEmpty) names[i] = saved;
    }
    if (!isClosed && generation == _loadGeneration) {
      emit(state.copyWith(names: names));
    }
  }

  /// Renames track [channel] and persists the new [name]. A failed save keeps
  /// the name for this run.
  Future<void> rename(int channel, String name) async {
    try {
      await _rename(channel, name);
    } on Object catch (error, stackTrace) {
      addError(error, stackTrace);
    }
  }

  /// Renames each channel in [names], for a new session's template. Every
  /// name is tried, so one failed write does not leave the rest unwritten;
  /// the first failure is thrown for the session to report.
  Future<void> renameAll(Map<int, String> names) async {
    (Object, StackTrace)? failure;
    for (final MapEntry(key: channel, value: name) in names.entries) {
      try {
        await _rename(channel, name);
      } on Object catch (error, stackTrace) {
        failure ??= (error, stackTrace);
      }
    }
    if (failure case (final error, final stackTrace)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _rename(int channel, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || channel < 0 || channel >= state.names.length) return;
    _loadGeneration++;
    final names = [...state.names]..[channel] = trimmed;
    emit(state.copyWith(names: names));
    await _settings.saveTrackName(channel, trimmed);
  }
}
