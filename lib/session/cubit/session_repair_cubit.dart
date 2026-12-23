import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/library/application/audio_export.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'session_repair_state.dart';

/// Finds an intact copy of each recording that stopped the session [_id]
/// from opening, on Internal and on the connected drives, and puts them in
/// place together (SEG-58). Until then nothing is written: closing it leaves
/// the session as it was.
class SessionRepairCubit({
  required final SessionRepository _sessions,
  required final StorageRepository _storage,
  required final SessionId _id,
  required List<AudioToRepair> recordings,
}) extends Cubit<SessionRepairState> {
  /// Creates the cubit for the session with its [recordings].
  this : super(SessionRepairState(recordings: recordings)) {
    _volumes = _storage.volumes.listen(_onVolumes);
  }

  late final StreamSubscription<List<RemovableVolume>> _volumes;

  /// Counts the searches: only the last one asked for is shown.
  int _search = 0;

  /// Looks for copies of [recording] and shows them to choose from.
  Future<void> find(AudioToRepair recording) async {
    if (state.repairing || recording.identity == null) return;
    emit(state.copyWith(finding: () => recording, copies: () => null));
    await _look(recording);
  }

  /// Back to the recordings, with nothing chosen.
  void back() {
    _search++;
    emit(state.copyWith(finding: () => null, copies: () => null));
  }

  /// Takes [copy] for the recording being looked for.
  void choose(AudioCopy copy) {
    final recording = state.finding;
    if (recording == null) return;
    _search++;
    emit(
      state.copyWith(
        finding: () => null,
        copies: () => null,
        chosen: {...state.chosen, recording: copy},
      ),
    );
  }

  /// Puts every chosen copy in place. All of them or none: a failure keeps
  /// the choices, less the copy that is gone.
  Future<void> repair() async {
    if (!state.ready || state.repairing) return;
    emit(state.copyWith(repairing: true));
    SessionRepairFailure? failure;
    var chosen = state.chosen;
    try {
      await _reading(
        (drives) => _sessions.repairAudio(
          _id,
          chosen,
          // A drive that could not be held is leaving, or gone.
          stopped: (copy) =>
              copy.onDrive &&
              !drives.entries.any(
                (d) => _isOn(d.key, copy) && !d.value.isStopRequested,
              ),
        ),
        wanted: (mount) => chosen.values.any((copy) => _isOn(mount, copy)),
      );
    } on SessionCopyLost catch (lost) {
      failure = SessionRepairFailure.copyGone;
      chosen = {...chosen}..remove(lost.recording);
    } on GuardRefused {
      failure = SessionRepairFailure.busy;
    } on Object {
      failure = SessionRepairFailure.failed;
    }
    if (isClosed) return;
    if (failure != null) chosen = _stillThere(chosen, _storage.current);
    emit(
      state.copyWith(
        repairing: false,
        repaired: failure == null,
        failure: failure,
        chosen: chosen,
      ),
    );
  }

  Future<void> _look(AudioToRepair recording) async {
    final search = ++_search;
    List<AudioCopy> copies;
    try {
      copies = await _reading(
        (drives) => _sessions.findCopies(
          recording,
          backups: [
            for (final mount in drives.keys)
              '$mount/${AudioExportFolders.sessions}',
          ],
          stopped: () =>
              isClosed ||
              search != _search ||
              drives.values.any((read) => read.isStopRequested),
        ),
      );
    } on Object {
      copies = const [];
    }
    if (isClosed || search != _search) return;
    emit(state.copyWith(copies: () => copies));
  }

  /// Runs [body] with the drives it may read by their mounts, each held for a
  /// read that gives way to its eject. Only those [wanted], when given.
  Future<T> _reading<T>(
    Future<T> Function(Map<String, YieldingRead> drives) body, {
    bool Function(String mount)? wanted,
  }) async {
    final drives = <String, YieldingRead>{};
    for (final volume in _storage.current) {
      final mount = volume.mountPoint;
      if (!volume.readable || mount == null) continue;
      if (wanted != null && !wanted(mount)) continue;
      final read = _storage.beginYieldingRead(
        volume.generation,
        ReadPurpose.audioCopy,
      );
      if (read != null) drives[mount] = read;
    }
    try {
      return await body(drives);
    } finally {
      for (final read in drives.values) {
        read.release();
      }
    }
  }

  static bool _isOn(String mount, AudioCopy copy) =>
      copy.onDrive && copy.path.startsWith('$mount/');

  /// A copy on a drive that left is no longer chosen, and one being looked
  /// for may have come.
  void _onVolumes(List<RemovableVolume> volumes) {
    // The copy under way looks at the drives itself when it ends.
    if (state.repairing) return;
    final chosen = _stillThere(state.chosen, volumes);
    if (chosen.length != state.chosen.length) {
      emit(
        state.copyWith(chosen: chosen, failure: SessionRepairFailure.copyGone),
      );
    }
    if (state.finding case final recording?) {
      emit(state.copyWith(copies: () => null, failure: state.failure));
      unawaited(_look(recording));
    }
  }

  static Map<AudioToRepair, AudioCopy> _stillThere(
    Map<AudioToRepair, AudioCopy> chosen,
    List<RemovableVolume> volumes,
  ) => {
    for (final MapEntry(key: recording, value: copy) in chosen.entries)
      if (!copy.onDrive ||
          volumes.any((v) => v.readable && _isOn(v.mountPoint!, copy)))
        recording: copy,
  };

  @override
  Future<void> close() async {
    await _volumes.cancel();
    await super.close();
  }
}
