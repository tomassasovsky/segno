import 'dart:async';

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

  /// The names given while the stored ones were not known, which go over them.
  final Map<int, String> _early = {};

  /// How many times a session's names replaced those shown.
  int _installs = 0;

  /// Completes when the session operation that holds renames back ends.
  Future<void>? _held;

  /// Restores the names of the last run. A failed read is reported, keeps the
  /// names shown, and is tried again by the next call.
  Future<void> load() async {
    if (_known) return;
    await (_loading ??= _restore());
    if (!_known) _loading = null;
  }

  Future<void> _restore() async {
    try {
      final console = await _settings.loadConsoleTrackNames(state.names.length);
      final names = await _settings.loadTrackNames() ?? console;
      if (_known || isClosed) return;
      _known = true;
      emit(
        TracksState(names: _listOf({...names, ..._early}), console: console),
      );
      if (_early.isEmpty) return;
      _early.clear();
      await _settings.saveTrackNames(state.given);
    } on Object catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
    }
  }

  /// Loads the names, or throws when they cannot be read: a session must not
  /// be saved with default names over the ones it had.
  Future<void> settle() async {
    await load();
    if (!_known) throw StateError('the track names could not be read');
  }

  /// Holds renames back until [end] completes. A session being saved, opened
  /// or started reads or replaces the names, and a rename in the middle of it
  /// would belong to neither session.
  void holdRenames(Future<void> end) {
    _held = end;
    unawaited(
      end.whenComplete(() {
        if (identical(_held, end)) _held = null;
      }),
    );
  }

  /// Renames track [channel] and persists the new [name]. While the stored
  /// names cannot be read, the new one is only shown: it is written with them
  /// once they can. A rename held back while another session's names came in
  /// is dropped: it was for a track of the session that left. A failed save
  /// keeps the name for this run.
  Future<void> rename(int channel, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || channel < 0 || channel >= state.names.length) return;
    final installs = _installs;
    while (_held != null) {
      await _held;
    }
    if (isClosed || installs != _installs) return;
    emit(
      TracksState(
        names: [...state.names]..[channel] = trimmed,
        console: state.console,
      ),
    );
    if (!_known) {
      _early[channel] = trimmed;
      return await load();
    }
    try {
      await _settings.saveTrackNames(state.given);
    } on Object catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
    }
  }

  /// Writes the names shown again, after a session whose names could not be
  /// written.
  Future<void> save() => _settings.saveTrackNames(state.given);

  /// Replaces every name with those a session carries, by channel; a track
  /// that is not in [names] gets its default one.
  Future<void> install(Map<int, String> names) async {
    _known = true;
    _early.clear();
    _installs++;
    emit(TracksState(names: _listOf(names), console: state.console));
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
