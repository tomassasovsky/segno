import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/looper/model/stored_track_name.dart';
import 'package:settings_repository/settings_repository.dart';

part 'tracks_state.dart';

/// The names of the tracks on the stage. They are saved with the session
/// (SEG-252): opening one installs its names, and until then a restart keeps
/// the last ones, from the settings.
///
/// The track cursor and active bank are NOT here — they are control state,
/// owned (once, for every surface) by `ControlOverlayCubit`; the record/mute
/// mode likewise.
class TracksCubit({
  required final SettingsRepository _settings,
  int trackCount = TracksState.tracksPerBank * TracksState.bankCountMax,
}) extends Cubit<TracksState> {
  /// Creates a [TracksCubit] for [trackCount] tracks.
  this
    : super(
        TracksState(names: List.generate(trackCount, storedDefaultTrackName)),
      );

  Future<void>? _loading;

  /// Whether the state holds the stored names, so writing it loses none.
  bool _known = false;

  /// Restores the names of the last run. A failed read is reported, keeps the
  /// default names, and is tried again by the next call.
  Future<void> load() async {
    if (_known) return;
    await (_loading ??= _restore());
    if (!_known) _loading = null;
  }

  Future<void> _restore() async {
    try {
      final names =
          await _settings.loadTrackNames() ??
          await _settings.loadConsoleTrackNames(state.names.length);
      if (_known || isClosed) return;
      _known = true;
      emit(TracksState(names: _listOf(names)));
    } on Object catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
    }
  }

  /// Renames track [channel] and persists the new [name]. While the stored
  /// names cannot be read, the new one is kept for this run only: writing it
  /// would replace the others with their defaults.
  Future<void> rename(int channel, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || channel < 0 || channel >= state.names.length) return;
    if (!_known) await load();
    if (isClosed) return;
    emit(TracksState(names: [...state.names]..[channel] = trimmed));
    if (_known) await _settings.saveTrackNames(state.given);
  }

  /// Replaces every name with those a session carries, by channel; a track
  /// that is not in [names] gets its default one.
  Future<void> install(Map<int, String> names) async {
    _known = true;
    emit(TracksState(names: _listOf(names)));
    await _settings.saveTrackNames(state.given);
  }

  List<String> _listOf(Map<int, String> names) => [
    for (var channel = 0; channel < state.names.length; channel++)
      switch (names[channel]?.trim()) {
        final name? when name.isNotEmpty => name,
        _ => storedDefaultTrackName(channel),
      },
  ];
}
