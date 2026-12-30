import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/library/application/audio_export.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'session_repair_state.dart';

/// Looks for an intact copy of each recording that stopped the session [_id]
/// from opening, on Internal and on the connected drives, and puts the ones
/// chosen in place together (SEG-58). When some have no copy anywhere, it can
/// make a new session without them instead, and this one stays as it is.
/// Until then nothing is written: closing it leaves the session as it was.
class SessionRepairCubit({
  required final SessionRepository _sessions,
  required final StorageRepository _storage,
  required final SessionId _id,
  required List<AudioToRepair> recordings,

  /// The player's settings now, for a session of an older schema.
  required final Future<SessionSettings> Function() _liveSettings,
}) extends Cubit<SessionRepairState> {
  /// Creates the cubit for the session with its [recordings] and starts
  /// looking for them.
  this : super(SessionRepairState(recordings: recordings)) {
    _drives = _drivesIn(_storage.current);
    _volumes = _storage.volumes.listen(_onVolumes);
    unawaited(_look());
  }

  late final StreamSubscription<List<RemovableVolume>> _volumes;

  /// The drives the last search was for.
  late Set<(int, String?, RemovableVolumeStatus)> _drives;

  /// Counts the searches: only the last one begun goes on.
  int _search = 0;

  /// Shows the copies of [recording] to choose from, looking for them before
  /// any other's.
  Future<void> find(AudioToRepair recording) async {
    if (state.repairing || recording.identity == null) return;
    // One whose search failed is looked for again.
    final searched = state.found[recording] != null;
    emit(
      state.copyWith(
        finding: () => recording,
        found: searched ? null : ({...state.found}..remove(recording)),
        without: searched ? null : () => null,
      ),
    );
    if (!searched) await _look();
  }

  /// Back to the recordings, with nothing chosen.
  void back() => emit(state.copyWith(finding: () => null));

  /// Takes [copy] for the recording being looked for.
  void choose(AudioCopy copy) {
    final recording = state.finding;
    if (recording == null) return;
    emit(
      state.copyWith(
        finding: () => null,
        chosen: {...state.chosen, recording: copy},
      ),
    );
  }

  /// Puts every chosen copy in place. All of them or none: a failure keeps
  /// the choices, less the copy that is gone.
  Future<void> repair() async {
    if (!state.ready) return;
    await _write((stopped) async {
      await _sessions.repairAudio(_id, state.chosen, stopped: stopped);
      return (id: _id, conversion: null);
    });
  }

  /// Makes a new session with what this one still plays, without the
  /// recordings that have no copy. This one is not written.
  Future<void> openWithout() async {
    if (state.offered == null) return;
    await _write(
      (stopped) => _sessions.copyWithoutAudio(
        _id,
        recordings: state.recordings,
        copies: state.chosen,
        liveSettings: _liveSettings,
        stopped: stopped,
      ),
    );
  }

  /// The sheet closed to open [SessionRepairState.toOpen], so what becomes of
  /// it is no longer up to this cubit.
  void handOver() => _handedOver = true;

  bool _handedOver = false;

  /// Deletes [made] when it is a new session that nobody is left to open.
  Future<void> _discard(SessionCopy? made) async {
    if (made == null || made.id == _id || _handedOver) return;
    try {
      await _sessions.deleteSession(made.id);
    } on Object {
      // It stays in the Library.
    }
  }

  /// Runs [write], which answers what to open, holding the drives the
  /// chosen copies are on.
  Future<void> _write(
    Future<SessionCopy> Function(bool Function(AudioCopy copy) stopped) write,
  ) async {
    if (state.repairing) return;
    emit(state.copyWith(repairing: true));
    SessionCopy? toOpen;
    SessionRepairFailure? failure;
    var chosen = state.chosen;
    try {
      toOpen = await _reading(
        (drives) => write(
          // A drive that could not be held is leaving, or gone.
          (copy) =>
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
    if (isClosed) {
      await _discard(toOpen);
      return;
    }
    if (failure == null) {
      emit(state.copyWith(repairing: false, toOpen: toOpen));
      return;
    }
    // A copy that is gone, and drives that changed meanwhile, are looked for
    // again.
    final drives = _drivesIn(_storage.current);
    final again =
        failure == SessionRepairFailure.copyGone ||
        !_sameDrives(drives, _drives);
    _drives = drives;
    emit(
      state.copyWith(
        repairing: false,
        failure: failure,
        chosen: _stillThere(chosen, _storage.current),
        found: again ? const {} : null,
        without: again ? () => null : null,
      ),
    );
    if (again) await _look();
  }

  /// Looks for every recording without a copy, one after another, the one
  /// being shown first.
  Future<void> _look() async {
    final search = ++_search;
    while (true) {
      final recording = _next();
      if (recording == null) break;
      final (:copies, :gaveWay) = await _copiesOf(recording, search);
      if (isClosed || search != _search) return;
      // A drive is being ejected: [_onVolumes] looks again without it.
      if (gaveWay) return;
      emit(
        state.copyWith(
          found: {...state.found, recording: copies},
          // Worked out again below, from all that is lost.
          without: () => null,
          failure: state.failure,
        ),
      );
    }
    final lost = state.recordings.where(state.isLost).toList();
    if (lost.isEmpty) return;
    SessionWithoutAudio? without;
    try {
      without = await _sessions.withoutAudio(_id, lost);
    } on Object {
      // Its manifest cannot be read now: nothing to offer.
      return;
    }
    if (isClosed || search != _search) return;
    emit(
      state.copyWith(
        without: () => without,
        // Looked for again, as it asked.
        failure:
            without != null && state.failure == SessionRepairFailure.copyGone
            ? null
            : state.failure,
      ),
    );
  }

  AudioToRepair? _next() {
    bool waits(AudioToRepair r) =>
        r.identity != null && !state.found.containsKey(r);
    final shown = state.finding;
    if (shown != null && waits(shown)) return shown;
    return state.recordings
        .where((r) => waits(r) && !state.chosen.containsKey(r))
        .firstOrNull;
  }

  /// The copies of [recording], null when the search failed, and whether a
  /// drive gave way to its eject before all of it was looked at.
  Future<({List<AudioCopy>? copies, bool gaveWay})> _copiesOf(
    AudioToRepair recording,
    int search,
  ) async {
    var gaveWay = false;
    try {
      final copies = await _reading(
        (drives) => _sessions.findCopies(
          recording,
          backups: [
            for (final mount in drives.keys)
              '$mount/${AudioExportFolders.sessions}',
          ],
          stopped: () =>
              isClosed ||
              search != _search ||
              (gaveWay |= drives.values.any((read) => read.isStopRequested)),
        ),
      );
      return (copies: copies, gaveWay: gaveWay);
    } on Object {
      return (copies: null, gaveWay: gaveWay);
    }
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

  /// The drives as far as a search can tell them apart.
  static Set<(int, String?, RemovableVolumeStatus)> _drivesIn(
    List<RemovableVolume> volumes,
  ) => {
    for (final volume in volumes)
      (volume.generation, volume.mountPoint, volume.status),
  };

  static bool _sameDrives<T>(Set<T> a, Set<T> b) =>
      a.length == b.length && a.containsAll(b);

  /// A copy on a drive that left is no longer chosen, and one looked for may
  /// have come.
  void _onVolumes(List<RemovableVolume> volumes) {
    // A write under way looks at the drives itself when it ends.
    if (state.repairing || state.toOpen != null) return;
    final drives = _drivesIn(volumes);
    if (_sameDrives(drives, _drives)) return;
    _drives = drives;
    final chosen = _stillThere(state.chosen, volumes);
    emit(
      state.copyWith(
        found: const {},
        without: () => null,
        chosen: chosen,
        failure: chosen.length != state.chosen.length
            ? SessionRepairFailure.copyGone
            : state.failure,
      ),
    );
    unawaited(_look());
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
    unawaited(_volumes.cancel());
    // Closed at once: a copy that ends from here on is deleted by [_write].
    final closed = super.close();
    await _discard(state.toOpen);
    await closed;
  }
}
