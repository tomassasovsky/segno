import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/application/audio_export.dart';
import 'package:segno/library/model/library_listen_refusal.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'library_audio_state.dart';

/// Writes a recording's DAW project into its bundle
/// ([PerformanceRepository.writeDawProject]).
typedef DawProjectWriter = Future<Object?> Function(String dir);

/// Owns Library > Audio (#1178 Part 7): the `Performances` list (finished
/// recordings, the recovered ones kept and marked), the `Session exports`
/// list (each saved session's mixdown) and the `Saved audio` list (selected
/// tracks saved as one file), the selection's waveform and Listen,
/// `Copy to USB` through the [StorageRepository], `Make DAW project`, and
/// Delete of a recording or a saved file.
///
/// One copy runs at a time and belongs to its item: another item can be
/// selected while it runs, and its progress or its end is there when the
/// player comes back to it.
///
/// Every export is all or nothing on the drive and only reads internal
/// storage ([StorageRepository.exportToDrive]). It asks before a name
/// already on the drive is touched: the conflict is held until the player
/// picks `Keep both` or `Replace` ([resolveConflict]) or cancels.
///
/// The export of a recording or a saved file holds a `transfer` guard on it
/// for the whole copy, so its Delete (a `sessionWrite` on the same item) is
/// refused until the copy ends, even from a Library opened later; the card
/// shows the copy's purpose beside Delete while it runs (`deleteBlockedBy`).
/// The DAW project and the DAW package wait for the take's render: its stems
/// are written in place while it runs.
///
/// Listen uses the engine's one audition voice, as the Sessions tab's
/// Listen does; the page stops the one when it shows the other, and this
/// cubit stops its own on a new selection, a list change and its close.
class LibraryAudioCubit({
  required final PerformanceRepository _performance,
  required final SessionRepository _sessions,
  required StorageRepository storage,
  required final GuardRegistry _guards,
  // The editor's bloc parser reads this nullable parameter as a method.
  // ignore: prefer_void_public_cubit_methods
  DawProjectWriter? dawProject,
  final Duration _previewPoll = const Duration(milliseconds: 100),
}) extends Cubit<LibraryAudioState> {
  /// Creates a [LibraryAudioCubit].
  this : super(const LibraryAudioState());

  final StorageRepository _storage = storage;
  final DawProjectWriter _dawProject =
      dawProject ?? _performance.writeDawProject;

  /// How many peaks [LibraryAudioState.peaks] holds: the board's bars.
  static const int peakCount = 93;

  int _selectRequest = 0;
  int _previewRequest = 0;
  Timer? _previewTimer;
  bool _previewSeenPlaying = false;
  int _previewPollsBeforePlaying = 0;

  /// The copy that runs, or waits on a conflict answer or a drive.
  ({LibraryAudioItem item, LibraryAudioExportKind kind, String purpose})?
  _pending;
  bool _cancelRequested = false;

  /// Reads the lists. The selection stays when its item is still there.
  Future<void> load() async {
    final List<CaptureSummary> captures;
    final List<SessionSummary> sessions;
    final List<SavedAudio> files;
    try {
      captures = await _performance.listCaptures();
      sessions = await _sessions.listSessions();
      files = await _performance.listSavedAudio();
    } on Object {
      if (!isClosed) emit(state.copyWith(loaded: true));
      return;
    }
    final mixdowns = <LibraryMixdown>[];
    for (final session in sessions) {
      if (session.unreadable) continue;
      final mixdown = await _sessions.mixdownOf(session.id);
      if (mixdown != null) mixdowns.add(LibraryMixdown(session, mixdown));
    }
    if (isClosed) return;
    final recordings = [for (final c in captures) LibraryRecording(c)];
    final saved = [for (final f in files) LibrarySavedAudio(f)];
    final keys = {
      for (final i in recordings) i.key,
      for (final i in mixdowns) i.key,
      for (final i in saved) i.key,
    };
    final keep = keys.contains(state.selectedKey);
    if (!keep) stopPreview();
    emit(
      state.copyWith(
        loaded: true,
        recordings: recordings,
        mixdowns: mixdowns,
        saved: saved,
        clearSelection: !keep,
      ),
    );
  }

  /// Shows [folder]'s list.
  void openFolder(LibraryAudioFolder folder) {
    if (folder == state.folder) return;
    stopPreview();
    emit(
      state.copyWith(
        folder: folder,
        query: '',
        clearSelection: true,
        clearError: true,
        clearExport: _failureSeen,
        dawProjectWritten: false,
      ),
    );
  }

  /// Shows the file just saved at [path], selected in its list.
  Future<void> showSaved(String path) async {
    openFolder(LibraryAudioFolder.saved);
    search('');
    await load();
    if (isClosed) return;
    final item = state.saved.where((i) => i.key == path).firstOrNull;
    if (item != null) await select(item);
  }

  /// Whether the last copy failed and the selected item has said so: moving
  /// on from it drops the message.
  bool get _failureSeen => state.selectedExport is LibraryExportFailed;

  /// Filters the list by [query], a case-insensitive substring.
  void search(String query) => emit(state.copyWith(query: query));

  /// Selects [item] and reads its waveform.
  Future<void> select(LibraryAudioItem item) async {
    final request = ++_selectRequest;
    if (state.preview?.key != item.key) stopPreview();
    emit(
      state.copyWith(
        selectedKey: item.key,
        clearPeaks: true,
        clearRefusal: true,
        clearError: true,
        clearExport: _failureSeen,
        dawProjectWritten: false,
        deleteBlockedBy: _deleteBlocker(item),
        clearDeleteBlockedBy: _deleteBlocker(item) == null,
      ),
    );
    List<double>? peaks;
    try {
      peaks = switch (item) {
        LibraryRecording(:final capture) => await _performance.readPeaks(
          capture,
          buckets: peakCount,
        ),
        LibraryMixdown(:final session) => await _sessions.readMixdownPeaks(
          session.id,
          buckets: peakCount,
        ),
        LibrarySavedAudio(:final file) =>
          await _performance.readSavedAudioPeaks(file.path, buckets: peakCount),
      };
    } on Object {
      peaks = null;
    }
    if (isClosed || request != _selectRequest || peaks == null) return;
    emit(state.copyWith(peaks: peaks));
  }

  /// The purpose of the operation that would refuse [item]'s Delete now (an
  /// export of it, from this Library or one opened before), or null.
  String? _deleteBlocker(LibraryAudioItem item) {
    if (item is LibraryMixdown) return null;
    final blockers = _guards.blockers(
      GuardKind.sessionWrite,
      GuardScope.internal(item: item.key),
    );
    return blockers.isEmpty ? null : blockers.first.purpose;
  }

  /// Plays the selected item through the audition voice, or stops it when
  /// it plays or is still starting. A refusal is kept in
  /// [LibraryAudioState.previewRefusal]. A start withdrawn or superseded
  /// while its file decoded never reaches the voice (`stillWanted`).
  Future<void> preview() async {
    final item = state.selected;
    if (item == null) return;
    if (state.preview != null) {
      stopPreview();
      return;
    }
    final request = ++_previewRequest;
    bool wanted() => !isClosed && request == _previewRequest;
    emit(
      state.copyWith(
        clearRefusal: true,
        preview: LibraryAudioPreview(
          key: item.key,
          frames: 0,
          sampleRate: 0,
          starting: true,
        ),
      ),
    );
    AuditionStart started;
    try {
      started = switch (item) {
        LibraryRecording(:final capture) => await _performance.startAudition(
          capture,
          stillWanted: wanted,
        ),
        LibraryMixdown(:final session) => await _sessions.startAudition(
          session.id,
          stillWanted: wanted,
        ),
        LibrarySavedAudio(:final file) => await _performance.auditionSavedAudio(
          file.path,
          stillWanted: wanted,
        ),
      };
    } on Object {
      started = const AuditionStart(result: EngineResult.invalid);
    }
    if (!wanted()) {
      if (started.result == EngineResult.ok) _sessions.stopAudition();
      return;
    }
    if (started.result != EngineResult.ok) {
      emit(
        state.copyWith(
          clearPreview: true,
          previewRefusal: _refusalOf(started.result),
        ),
      );
      return;
    }
    _previewSeenPlaying = false;
    _previewPollsBeforePlaying = 0;
    emit(
      state.copyWith(
        preview: LibraryAudioPreview(
          key: item.key,
          frames: started.frames,
          sampleRate: started.rate,
          truncated: started.truncated,
        ),
      ),
    );
    _previewTimer = Timer.periodic(_previewPoll, (_) => _pollPreview());
  }

  static LibraryListenRefusal _refusalOf(EngineResult result) =>
      switch (result) {
        EngineResult.notRunning => LibraryListenRefusal.noDevice,
        EngineResult.alreadyRunning => LibraryListenRefusal.performanceArmed,
        EngineResult.notReady => LibraryListenRefusal.busy,
        _ => LibraryListenRefusal.unplayable,
      };

  void _pollPreview() {
    final preview = state.preview;
    if (isClosed || preview == null) return;
    final now = _sessions.auditionState();
    if (now.playing) {
      _previewSeenPlaying = true;
      emit(state.copyWith(preview: preview.at(now.position)));
      return;
    }
    // Ended, or the engine ended it; a start gets a few polls to land.
    if (!_previewSeenPlaying && ++_previewPollsBeforePlaying < 5) return;
    // Never seen playing: withdraw it, so it cannot sound later unseen.
    if (!_previewSeenPlaying) _sessions.stopAudition();
    _endPreview();
  }

  /// Stops Listen, if it plays; a start still decoding stops itself when
  /// it lands.
  void stopPreview() {
    _previewRequest++;
    final preview = state.preview;
    if (preview == null) return;
    if (!preview.starting) _sessions.stopAudition();
    _endPreview();
  }

  void _endPreview() {
    _previewTimer?.cancel();
    _previewTimer = null;
    if (!isClosed) emit(state.copyWith(clearPreview: true));
  }

  /// `Copy to USB` on a recording: asks what to copy when a drive can take
  /// it, asks for a drive when there is none, and says so when the drive is
  /// read-only.
  void askWhatToCopy() {
    final item = state.selected;
    if (item == null || state.export is LibraryExportRunning) return;
    _pending = null;
    final drive = _driveFor(item);
    if (drive == null) return;
    emit(
      state.copyWith(
        export: LibraryExportChoosing(item.key, drive: drive.label),
        clearError: true,
        dawProjectWritten: false,
      ),
    );
  }

  /// Copies the selected item to the drive as [kind]: asks first when the
  /// name is taken, asks for a drive when there is none, says when the drive
  /// is full or read-only, and where the copy is once done. [purpose] names
  /// the copy beside the take's disabled Delete while it runs; the Storage
  /// page names the drive's lease as an export.
  Future<void> export(
    LibraryAudioExportKind kind, {
    required String purpose,
  }) async {
    final item = state.selected;
    if (item == null || state.export is LibraryExportRunning) return;
    _pending = (item: item, kind: kind, purpose: purpose);
    await _run(ConflictPolicy.ask);
  }

  /// Answers a taken name with [policy] (`Keep both` or `Replace`).
  Future<void> resolveConflict(ConflictPolicy policy) async {
    if (state.export is! LibraryExportConflict || _pending == null) return;
    await _run(policy);
  }

  /// `Try again` once a drive was asked for.
  Future<void> retryExport() async {
    if (state.export is! LibraryExportNeedsDrive) return;
    // The sheet closed on the answer: still no drive asks again.
    emit(state.copyWith(clearExport: true));
    if (_pending == null) {
      askWhatToCopy();
    } else {
      await _run(ConflictPolicy.ask);
    }
  }

  /// `Cancel`: stops a running copy at its next write (removing what it
  /// placed), or drops the question that was asked.
  void cancelExport() {
    if (state.export case final LibraryExportRunning running) {
      _cancelRequested = true;
      emit(state.copyWith(export: _running(running, cancelling: true)));
      return;
    }
    dismissExport();
  }

  /// `Done` on a finished copy.
  void dismissExport() {
    _pending = null;
    emit(state.copyWith(clearExport: true));
  }

  static LibraryExportRunning _running(
    LibraryExportRunning from, {
    double? fraction,
    bool? cancelling,
  }) => LibraryExportRunning(
    from.key,
    name: from.name,
    drive: from.drive,
    fraction: fraction ?? from.fraction,
    cancelling: cancelling ?? from.cancelling,
  );

  /// The drive a copy of [item] goes to; null, once the state says why, when
  /// none can take it.
  RemovableVolume? _driveFor(LibraryAudioItem item) {
    final volumes = _storage.current;
    final drive = volumes
        .where(
          (v) =>
              v.status == RemovableVolumeStatus.mounted && v.mountPoint != null,
        )
        .firstOrNull;
    if (drive != null) return drive;
    final readOnly = volumes.any(
      (v) => v.status == RemovableVolumeStatus.readOnly,
    );
    if (readOnly) _pending = null;
    emit(
      state.copyWith(
        export: readOnly
            ? LibraryExportFailed(item.key, LibraryAudioError.readOnly)
            : LibraryExportNeedsDrive(item.key),
        clearError: true,
        dawProjectWritten: false,
      ),
    );
    return null;
  }

  Future<void> _run(ConflictPolicy policy) async {
    final pending = _pending;
    if (pending == null) return;
    final item = pending.item;
    final drive = _driveFor(item);
    if (drive == null) return;
    stopPreview();
    if (_needsRender(pending.kind) && _performance.rendering) {
      _pending = null;
      emit(
        state.copyWith(
          export: LibraryExportFailed(
            item.key,
            LibraryAudioError.stillRendering,
          ),
        ),
      );
      return;
    }
    _cancelRequested = false;
    emit(
      state.copyWith(
        export: LibraryExportRunning(
          item.key,
          name: item.name,
          drive: drive.label,
        ),
        clearError: true,
        dawProjectWritten: false,
      ),
    );
    final scratch = item is LibraryMixdown
        ? _sessions.createExportScratch()
        : null;
    OperationGuard? reading;
    void end(LibraryAudioExport? export) {
      if (isClosed) return;
      emit(state.copyWith(export: export, clearExport: export == null));
    }

    try {
      // Held for the whole copy: the item's Delete waits for it.
      if (item is! LibraryMixdown) {
        reading = _guards.enter(
          GuardKind.transfer,
          GuardScope.internal(item: item.key),
          purpose: pending.purpose,
        );
      }
      void progress(double fraction) {
        if (isClosed) return;
        if (state.export case final LibraryExportRunning running) {
          emit(state.copyWith(export: _running(running, fraction: fraction)));
        }
      }

      final plan = await _planFor(
        item,
        pending.kind,
        scratch,
        onProgress: progress,
      );
      await _storage.exportToDrive(
        plan,
        generation: drive.generation,
        policy: policy,
        purpose: WritePurpose.export,
        cancelled: () => _cancelRequested,
        onProgress: progress,
      );
      _pending = null;
      end(
        LibraryExportDone(
          item.key,
          drive: drive.label,
          folder: plan.folder.split('/').last,
        ),
      );
    } on NameConflict {
      end(LibraryExportConflict(item.key, name: item.name));
    } on StorageVolumeLost {
      end(LibraryExportNeedsDrive(item.key));
    } on StorageUnsupported {
      end(LibraryExportNeedsDrive(item.key));
    } on DriveExportCancelled {
      _pending = null;
      end(null);
    } on Object catch (e) {
      _pending = null;
      end(
        LibraryExportFailed(item.key, switch (e) {
          StorageFull() => LibraryAudioError.notEnoughSpace,
          StorageReadOnly() => LibraryAudioError.readOnly,
          StorageFileTooLarge() => LibraryAudioError.tooLargeForDrive,
          StorageBusy() || GuardRefused() => LibraryAudioError.exportBusy,
          _ => LibraryAudioError.exportFailed,
        }),
      );
    } finally {
      reading?.release();
      if (scratch != null) _sessions.deleteExportScratch(scratch);
      final selected = isClosed ? null : state.selected;
      if (selected != null) {
        final blocker = _deleteBlocker(selected);
        emit(
          state.copyWith(
            deleteBlockedBy: blocker,
            clearDeleteBlockedBy: blocker == null,
          ),
        );
      }
    }
  }

  /// Whether [kind] reads the take's rendered stems or writes its project.
  static bool _needsRender(LibraryAudioExportKind kind) =>
      kind == LibraryAudioExportKind.dawPackage;

  /// The files [kind] of [item] writes. A session export stages them in
  /// [scratch], which the caller creates and always deletes. A render the
  /// plan needs first tells [onProgress].
  Future<DriveExportPlan> _planFor(
    LibraryAudioItem item,
    LibraryAudioExportKind kind,
    String? scratch, {
    required void Function(double fraction) onProgress,
  }) async {
    switch (item) {
      case LibraryRecording(:final capture):
        final name = driveSafeName(capture.name);
        if (kind == LibraryAudioExportKind.dawPackage) {
          // A take rendered before the lanes had stems of their own renders
          // them first (#1824), shown and cancelled as the copy is.
          if (!await _ensureStems(
            capture.path,
            cancelled: () => _cancelRequested,
            onProgress: onProgress,
          )) {
            if (_cancelRequested) throw const DriveExportCancelled();
            throw StemsNotRendered(capture.path);
          }
          // Written afresh, not reused: a set an earlier version wrote may
          // be one Live refuses (#1791), and writing one reads no audio.
          await _dawProject(capture.path);
          final files = _performance.dawPackageFiles(capture);
          return DriveExportPlan(
            name: name,
            folder: AudioExportFolders.performances,
            package: true,
            files: [
              for (final f in files) DriveExportFile('${capture.path}/$f', f),
            ],
            // A set lands as a Live Project, which Live saves in place
            // (#1837).
            folders: [
              if (files.contains(PerformanceRepository.dawProjectFiles.first))
                liveProjectInfoFolder,
            ],
          );
        }
        final parts = capture.masterParts;
        return DriveExportPlan(
          name: name,
          folder: AudioExportFolders.performances,
          files: [
            for (final p in parts)
              DriveExportFile(
                '${capture.path}/${p.file}',
                parts.length == 1
                    ? '{name}.wav'
                    : '{name} · Part ${p.index.toString().padLeft(3, '0')}'
                          '.wav',
              ),
          ],
          // Replace takes away every file of an earlier export of this
          // name, so no part of another take stays beside the new ones.
          earlier: RegExp('^${RegExp.escape(name)}( · Part \\d{3})?\\.wav\$'),
        );
      case LibraryMixdown(:final session):
        final name = driveSafeName(session.name);
        final dir = scratch!;
        if (kind == LibraryAudioExportKind.stems) {
          await _sessions.exportStems(session.id, dir);
          return DriveExportPlan(
            name: '$name stems',
            folder: AudioExportFolders.sessions,
            package: true,
            files: [
              for (final f in _sessions.exportedFiles(dir))
                DriveExportFile('$dir/$f', f),
            ],
          );
        }
        final mixdown = '$dir/mixdown.wav';
        await _sessions.exportMixdown(session.id, mixdown);
        return DriveExportPlan(
          name: name,
          folder: AudioExportFolders.sessions,
          files: [DriveExportFile(mixdown, '{name}.wav')],
        );
      case LibrarySavedAudio(:final file):
        return DriveExportPlan(
          name: driveSafeName(file.name),
          folder: AudioExportFolders.savedAudio,
          files: [DriveExportFile(file.path, '{name}.wav')],
        );
    }
  }

  /// Whether the take in [dir] has its stems, rendering them first when it
  /// has none ([PerformanceRepository.renderStems]).
  Future<bool> _ensureStems(
    String dir, {
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) async =>
      _performance.stemsRendered(dir) ||
      await _performance.renderStems(
        dir,
        cancelled: cancelled,
        onProgress: onProgress,
      );

  /// `Make DAW project`: writes `project.als` and `fx-chains.txt` into the
  /// selected recording's bundle. How it ended is said only while that
  /// recording is still the selected one.
  Future<void> writeProject() async {
    final item = state.selected;
    if (item is! LibraryRecording) return;
    if (_performance.rendering) {
      emit(
        state.copyWith(
          error: LibraryAudioError.stillRendering,
          clearExport: _failureSeen,
          dawProjectWritten: false,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        clearError: true,
        clearExport: _failureSeen,
        dawProjectWritten: false,
      ),
    );
    try {
      // A take rendered before the lanes had stems of their own renders
      // them first (#1824); a render that fails leaves its project alone.
      if (!await _ensureStems(item.capture.path)) {
        throw StemsNotRendered(item.capture.path);
      }
      await _dawProject(item.capture.path);
    } on Object {
      if (!isClosed && state.selectedKey == item.key) {
        emit(state.copyWith(error: LibraryAudioError.dawProjectFailed));
      }
      return;
    }
    if (isClosed) return;
    if (state.selectedKey == item.key) {
      emit(state.copyWith(dawProjectWritten: true));
    }
    await load();
  }

  /// Deletes the selected recording or saved file from internal storage,
  /// after the page confirmed it.
  Future<void> deleteSelected() async {
    final item = state.selected;
    if (item == null || item is LibraryMixdown) return;
    stopPreview();
    emit(
      state.copyWith(
        clearError: true,
        clearExport: _failureSeen,
        dawProjectWritten: false,
      ),
    );
    try {
      switch (item) {
        case LibraryRecording(:final capture):
          await _performance.deleteCapture(capture);
        case LibrarySavedAudio(:final file):
          await _performance.deleteSavedAudio(file.path);
        case LibraryMixdown():
          return;
      }
    } on Object catch (e) {
      if (!isClosed) {
        emit(
          state.copyWith(
            error: e is PerformanceCaptureBusy || e is GuardRefused
                ? LibraryAudioError.deleteBusy
                : LibraryAudioError.deleteFailed,
          ),
        );
      }
      return;
    }
    await load();
  }

  @override
  Future<void> close() {
    stopPreview();
    _previewTimer?.cancel();
    return super.close();
  }
}
