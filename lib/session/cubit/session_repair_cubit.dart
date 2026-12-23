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
        (_, stopped) => _sessions.repairAudio(_id, chosen, stopped: stopped),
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
        (mounts, stopped) => _sessions.findCopies(
          recording,
          backups: [
            for (final mount in mounts) '$mount/${AudioExportFolders.sessions}',
          ],
          stopped: () => isClosed || search != _search || stopped(),
        ),
      );
    } on Object {
      copies = const [];
    }
    if (isClosed || search != _search) return;
    emit(state.copyWith(copies: () => copies));
  }

  /// Runs [body] with the mounts of the drives it may read, each held for a
  /// read that gives way to its eject: `stopped` says when one was asked for.
  Future<T> _reading<T>(
    Future<T> Function(List<String> mounts, bool Function() stopped) body,
  ) async {
    final reads = <YieldingRead>[];
    final mounts = <String>[];
    for (final volume in _storage.current) {
      final mount = volume.mountPoint;
      if (!volume.readable || mount == null) continue;
      final read = _storage.beginYieldingRead(
        volume.generation,
        ReadPurpose.audioCopy,
      );
      if (read == null) continue;
      reads.add(read);
      mounts.add(mount);
    }
    try {
      return await body(mounts, () => reads.any((r) => r.isStopRequested));
    } finally {
      for (final read in reads) {
        read.release();
      }
    }
  }

  /// A copy on a drive that left is no longer chosen, and one being looked
  /// for may have come.
  void _onVolumes(List<RemovableVolume> volumes) {
    // The copy under way says itself what it lost.
    if (state.repairing) return;
    final mounts = _mounts(volumes);
    final chosen = {
      for (final MapEntry(key: recording, value: copy) in state.chosen.entries)
        if (!copy.onDrive || mounts.any((m) => copy.path.startsWith('$m/')))
          recording: copy,
    };
    if (chosen.length != state.chosen.length) {
      emit(
        state.copyWith(chosen: chosen, failure: SessionRepairFailure.copyGone),
      );
    }
    if (state.finding case final recording?) unawaited(_look(recording));
  }

  static List<String> _mounts(List<RemovableVolume> volumes) => [
    for (final volume in volumes)
      if (volume.readable) ?volume.mountPoint,
  ];

  @override
  Future<void> close() async {
    await _volumes.cancel();
    await super.close();
  }
}
