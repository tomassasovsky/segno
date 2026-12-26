import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/looper/model/stored_track_name.dart';
import 'package:segno/looper/model/track_rename_result.dart';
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

  /// The read in flight; false when it failed.
  Future<bool>? _loading;

  /// Whether the state holds the stored names, so writing it loses none.
  bool _known = false;

  /// How many times a session's names replaced those shown.
  int _installs = 0;

  /// How many times a rename was cancelled.
  int _cancels = 0;

  /// Completes when the name being written is stored or refused.
  Future<void>? _saving;

  /// Completes when the session operation that holds renames back ends.
  Future<void>? _held;

  /// Restores the names of the last run. A failed read is reported, keeps the
  /// names shown, and is tried again by the next call.
  Future<void> load() => _load();

  Future<bool> _load() async {
    if (_known) return true;
    final loaded = await (_loading ??= _restore());
    if (!_known) _loading = null;
    return loaded;
  }

  Future<bool> _restore() async {
    try {
      final console = await _settings.loadConsoleTrackNames(state.names.length);
      final names = await _settings.loadTrackNames() ?? console;
      if (_known || isClosed) return true;
      _known = true;
      emit(TracksState(names: _listOf(names), console: console));
      return true;
    } on Object catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
      return false;
    }
  }

  /// Loads the names and lets the one being written finish, or throws when
  /// they cannot be read: a session must not be saved with default names over
  /// the ones it had.
  Future<void> settle() async {
    await load();
    await _saving;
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

  /// Renames track [channel]: the new [name] is stored, then shown, and
  /// [onResult] hears what became of it. One that can't be stored changes
  /// nothing. It waits for a session operation that holds renames back and for
  /// the stored names; [cancelRename] while it waits, or another session's
  /// names coming in, drops it.
  Future<void> rename(
    int channel,
    String name, {
    void Function(TrackRenameResult result)? onResult,
  }) async {
    final result = await _rename(channel, name.trim());
    onResult?.call(result);
  }

  /// Drops a rename that is still waiting. One already being written goes on,
  /// so what is stored and what is shown stay the same.
  void cancelRename() => _cancels++;

  Future<TrackRenameResult> _rename(int channel, String name) async {
    if (name.isEmpty || channel < 0 || channel >= state.names.length) {
      return TrackRenameResult.dropped;
    }
    final installs = _installs;
    final cancels = _cancels;
    bool replaced() => isClosed || installs != _installs;
    bool dropped() => replaced() || cancels != _cancels;
    while (true) {
      if (dropped()) return TrackRenameResult.dropped;
      if (_held ?? _saving case final wait?) {
        await wait;
      } else if (_known) {
        break;
      } else if (!await _load()) {
        return dropped() ? TrackRenameResult.dropped : TrackRenameResult.failed;
      }
    }
    final next = TracksState(
      names: [...state.names]..[channel] = name,
      console: state.console,
    );
    final saving = Completer<void>();
    _saving = saving.future;
    try {
      await _settings.saveTrackRename(next.given);
      // An install writes the session's own names over it.
      if (replaced()) return TrackRenameResult.dropped;
      emit(next);
      return TrackRenameResult.saved;
    } on Object catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
      return replaced() ? TrackRenameResult.dropped : TrackRenameResult.failed;
    } finally {
      _saving = null;
      saving.complete();
    }
  }

  /// Writes the names shown again, after a session whose names could not be
  /// written. A name being written finishes first, so the old ones do not go
  /// over it.
  Future<void> save() async {
    while (_saving != null) {
      await _saving;
    }
    await _settings.saveTrackNames(state.given);
  }

  /// Replaces every name with those a session carries, by channel; a track
  /// that is not in [names] gets its default one.
  Future<void> install(Map<int, String> names) async {
    _known = true;
    _installs++;
    emit(TracksState(names: _listOf(names), console: state.console));
    await _saving;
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
