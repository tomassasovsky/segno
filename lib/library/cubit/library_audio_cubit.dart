import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/application/audio_export.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:segno/library/model/library_listen_refusal.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'library_audio_state.dart';

/// Writes a recording's DAW project into its bundle
/// ([PerformanceRepository.writeDawProject]).
typedef DawProjectWriter = Future<Object?> Function(String dir);

/// Owns Library > Audio (#1178 Part 7): the `Performances` list (finished
/// recordings, the recovered ones kept and marked), the `Session exports`
/// list (each saved session's mixdown), the `Saved audio` list (selected
/// tracks saved as one file) and the files on the USB drives that are in
/// (SEG-225), the selection's waveform and Listen,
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
  required final BackingAssetStore _files,
  required final GuardRegistry _guards,
  // The editor's bloc parser reads this nullable parameter as a method.
  // ignore: prefer_void_public_cubit_methods
  DawProjectWriter? dawProject,
  final Duration _previewPoll = const Duration(milliseconds: 100),
}) extends Cubit<LibraryAudioState> {
  /// Creates a [LibraryAudioCubit].
  this : super(LibraryAudioState(drives: _readable(storage.current))) {
    _volumes = _storage.volumes.listen(_onVolumes);
  }

  final StorageRepository _storage = storage;
  late final StreamSubscription<List<RemovableVolume>> _volumes;
  final DawProjectWriter _dawProject =
      dawProject ?? _performance.writeDawProject;

  /// How many peaks [LibraryAudioState.peaks] holds: the board's bars.
  static const int peakCount = 93;

  int _renames = 0;
  int _selectRequest = 0;

  /// The file asked for ([showRecording], [showSaved]), by its key, until
  /// one is selected or another folder is opened.
  String? _requested;

  /// Counts what was asked for: a load begun before the newest is dropped,
  /// as the newest has its own.
  int _requests = 0;
  int _previewRequest = 0;
  Timer? _previewTimer;
  bool _previewSeenPlaying = false;
  int _previewPollsBeforePlaying = 0;
  int _driveRequest = 0;

  /// The drives' files whose length is wanted, the next one last.
  final List<LibraryDriveAudio> _unmeasured = [];
  bool _measuring = false;

  /// The copy that runs, or waits on a conflict answer or a drive.
  ({LibraryAudioItem item, LibraryAudioExportKind kind, String purpose})?
  _pending;
  bool _cancelRequested = false;

  /// The drive the copy in hand goes to ([RemovableVolume.generation]): the
  /// only one, or the one the player chose. Kept through its questions, so
  /// no other drive takes its place unasked.
  int? _drive;

  /// The same drive by its [RemovableVolume.fingerprint], kept for a retry:
  /// with only another drive in, it asks. Null before a drive is known.
  String? _intendedDrive;

  /// Reads the lists. The selection stays when its item is still there. A
  /// list that does not read is emptied and marked
  /// ([LibraryAudioState.failedFolders]); while a copy or a render runs it
  /// stays as it was, so the running item keeps its progress and `Cancel`.
  /// A file asked for is selected once its list has it; a recording the list
  /// does not have says why ([LibraryAudioState.unlisted]).
  Future<void> load() async {
    final renames = _renames;
    final requests = _requests;
    final recordings = await _readRecordings();
    final mixdowns = await _readMixdowns();
    final saved = await _readSaved();
    final imported = await _readImported();
    final sought = _requested;
    final unlisted =
        sought == null ||
            recordings == null ||
            state.folder != LibraryAudioFolder.performances ||
            recordings.any((i) => i.key == sought)
        ? null
        : await _whyUnlisted(sought);
    if (isClosed || requests != _requests) return;
    // A rename since has made the list old.
    if (renames != _renames) return await load();
    final running = state.export is LibraryExportRunning;
    final shownRecordings =
        recordings ?? (running ? state.recordings : const []);
    final shownMixdowns = mixdowns ?? (running ? state.mixdowns : const []);
    final shownSaved = saved ?? (running ? state.saved : const []);
    final shownImported = imported ?? (running ? state.imported : const []);
    final keys = {
      for (final i in shownRecordings) i.key,
      for (final i in shownMixdowns) i.key,
      for (final i in shownSaved) i.key,
      for (final i in shownImported) i.key,
      for (final i in state.driveAudio) i.key,
    };
    final keep = keys.contains(state.selectedKey);
    if (!keep) stopPreview();
    emit(
      state.copyWith(
        loaded: true,
        failedFolders: {
          for (final (folder, list) in [
            (LibraryAudioFolder.performances, recordings),
            (LibraryAudioFolder.sessions, mixdowns),
            (LibraryAudioFolder.saved, saved),
            (LibraryAudioFolder.imported, imported),
          ])
            if (list == null &&
                (!running || state.failedFolders.contains(folder)))
              folder,
        },
        recordings: shownRecordings,
        mixdowns: shownMixdowns,
        saved: shownSaved,
        imported: shownImported,
        clearSelection: !keep,
        unlisted: _requested == null ? null : unlisted,
      ),
    );
    final found = state.items.where((i) => i.key == _requested).firstOrNull;
    if (found != null) await select(found);
  }

  /// The finished recordings, or null when they do not read.
  Future<List<LibraryRecording>?> _readRecordings() async {
    try {
      return [
        for (final capture in await _performance.listCaptures())
          LibraryRecording(capture),
      ];
    } on Object {
      return null;
    }
  }

  /// The sessions that have a mixdown, or null when they do not read.
  Future<List<LibraryMixdown>?> _readMixdowns() async {
    try {
      final mixdowns = <LibraryMixdown>[];
      for (final session in await _sessions.listSessions()) {
        if (session.unreadable) continue;
        final mixdown = await _sessions.mixdownOf(session.id);
        if (mixdown != null) mixdowns.add(LibraryMixdown(session, mixdown));
      }
      return mixdowns;
    } on Object {
      return null;
    }
  }

  /// The saved files, or null when they do not read.
  Future<List<LibrarySavedAudio>?> _readSaved() async {
    try {
      return [
        for (final file in await _performance.listSavedAudio())
          LibrarySavedAudio(file),
      ];
    } on Object {
      return null;
    }
  }

  /// The files copied from a drive, newest first, or null when they do not
  /// read.
  Future<List<LibraryImported>?> _readImported() async {
    try {
      final brought = [
        for (final asset in await _files.list())
          if (asset.importedAt case final at? when asset.available) (at, asset),
      ]..sort((a, b) => b.$1.compareTo(a.$1));
      return [for (final (_, asset) in brought) LibraryImported(asset)];
    } on Object {
      return null;
    }
  }

  /// Reads the files copied from a drive again, once another was.
  Future<void> refreshImported() async {
    final imported = await _readImported();
    if (isClosed || imported == null) return;
    emit(
      state.copyWith(
        imported: imported,
        failedFolders: {...state.failedFolders}
          ..remove(LibraryAudioFolder.imported),
      ),
    );
  }

  /// Shows [folder]'s list.
  void openFolder(LibraryAudioFolder folder) {
    if (folder == state.folder) return;
    _requested = null;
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
    if (folder == LibraryAudioFolder.drive) unawaited(_readDrives());
  }

  static List<LibraryAudioDrive> _readable(List<RemovableVolume> volumes) => [
    for (final volume in volumes)
      if (volume.readable) LibraryAudioDrive(volume.generation, volume.label),
  ];

  /// Follows the drives: the files of one that went leave the list, and with
  /// none left `Performances` shows again.
  void _onVolumes(List<RemovableVolume> volumes) {
    final drives = _readable(volumes);
    final gone = state.drives.where((d) => !drives.contains(d)).firstOrNull;
    if (gone == null && drives.length == state.drives.length) return;
    // What a listing finds from here on may be on a drive that went.
    _driveRequest++;
    final showing = state.folder == LibraryAudioFolder.drive;
    final closes = showing && drives.isEmpty;
    final left = [
      for (final item in state.driveAudio)
        if (drives.any((d) => d.generation == item.generation)) item,
    ];
    final selected = state.selected;
    final lost =
        closes || (selected is LibraryDriveAudio && !left.contains(selected));
    if (lost) stopPreview();
    // With a drive in again, that one went is old.
    final returned = gone == null && state.unlisted is LibraryDriveGone;
    emit(
      state.copyWith(
        drives: drives,
        driveAudio: left,
        readingDrives: false,
        folder: closes ? LibraryAudioFolder.performances : null,
        query: closes ? '' : null,
        clearSelection: lost || returned,
        unlisted: lost && gone != null
            ? LibraryDriveGone(
                gone.label,
                files: {
                  for (final item in state.driveAudio)
                    if (item.generation == gone.generation) item.key,
                },
              )
            : null,
      ),
    );
    if (showing && !closes) unawaited(_readDrives());
  }

  /// Looks for the audio files on every drive that is in.
  Future<void> _readDrives() async {
    final request = ++_driveRequest;
    emit(state.copyWith(readingDrives: true));
    final found = <LibraryDriveAudio>[];
    for (final drive in state.drives) {
      final paths = await _storage.listAudioFiles(
        drive.generation,
        extensions: LibraryDriveAudio.listed,
      );
      for (final path in paths) {
        found.add(
          LibraryDriveAudio.found(
            path,
            generation: drive.generation,
            drive: drive.label,
          ),
        );
      }
    }
    if (isClosed || request != _driveRequest) return;
    // A length that was read stays.
    final known = {for (final item in state.driveAudio) item.key: item};
    emit(
      state.copyWith(
        driveAudio: [for (final item in found) known[item.key] ?? item],
        readingDrives: false,
      ),
    );
  }

  /// Reads how long [item] is, if that is not known yet. The file asked for
  /// last is read first, one at a time. An eject stops it.
  Future<void> measure(LibraryDriveAudio item) async {
    if (!item.unmeasured) return;
    _unmeasured
      ..remove(item)
      ..add(item);
    if (_measuring) return;
    _measuring = true;
    try {
      while (_unmeasured.isNotEmpty && !isClosed) {
        final next = _unmeasured.removeLast();
        if (!state.driveAudio.contains(next)) continue;
        final measured = await _measured(next);
        // The file may have gone with its drive, and another come in its place.
        if (isClosed || measured == null || !state.driveAudio.contains(next)) {
          continue;
        }
        final refused =
            measured.problem != null && state.selectedKey == next.key;
        if (refused) stopPreview();
        emit(
          state.copyWith(
            driveAudio: [
              for (final item in state.driveAudio)
                if (item == next) measured else item,
            ],
            clearSelection: refused,
          ),
        );
      }
    } finally {
      _measuring = false;
    }
  }

  /// [item] with its length, or with why it has none; null when its drive
  /// stopped the reading.
  Future<LibraryDriveAudio?> _measured(LibraryDriveAudio item) =>
      _readingDrive(item, (stopped) async {
        try {
          final length = await _files.measure(
            item.path,
            cancelled: () => isClosed || stopped(),
          );
          return length == null
              ? null
              : item.measured(
                  frames: length.frames,
                  sampleRate: length.sampleRate,
                );
        } on BackingFailure catch (failure) {
          if (stopped()) return null;
          return item.refused(
            failure.reason == BackingFailureReason.tooLong
                ? LibraryFileProblem.tooLong
                : LibraryFileProblem.unreadable,
          );
        }
      });

  /// Runs [read] on [item]'s drive, which an eject stops through `stopped`.
  /// Null when the drive cannot be read.
  Future<T?> _readingDrive<T>(
    LibraryDriveAudio item,
    Future<T?> Function(bool Function() stopped) read,
  ) async {
    final reading = _storage.beginYieldingRead(
      item.generation,
      ReadPurpose.audioList,
    );
    if (reading == null) return null;
    try {
      return await read(() => reading.isStopRequested);
    } finally {
      reading.release();
    }
  }

  /// Shows the file just saved at [path], selected in its list.
  Future<void> showSaved(String path) => _show(LibraryAudioFolder.saved, path);

  /// Shows the recording in the directory [path], selected in Performances;
  /// one the list does not have says why ([LibraryAudioState.unlisted]).
  Future<void> showRecording(String path) =>
      _show(LibraryAudioFolder.performances, path);

  Future<void> _show(LibraryAudioFolder folder, String path) async {
    openFolder(folder);
    stopPreview();
    // Selected afresh, so the list scrolls to it even if it was selected.
    emit(state.copyWith(query: '', clearSelection: true));
    _requests++;
    _requested = path;
    await load();
  }

  Future<LibraryUnlisted> _whyUnlisted(String path) async {
    if (path.startsWith('${await _performance.exportsRoot()}/')) {
      return const LibraryRecordingGone();
    }
    final drive = _storage.current
        .where((d) => d.readable && path.startsWith('${d.mountPoint}/'))
        .firstOrNull;
    return drive != null && _performance.readManifest(path) == null
        ? const LibraryRecordingGone()
        : LibraryRecordingOnDrive(drive?.label);
  }

  /// Whether the last copy failed and the selected item has said so: moving
  /// on from it drops the message.
  bool get _failureSeen => state.selectedExport is LibraryExportFailed;

  /// Filters the list by [query], a case-insensitive substring.
  void search(String query) => emit(state.copyWith(query: query));

  /// Selects [item] and reads its waveform.
  Future<void> select(LibraryAudioItem item) async {
    _requested = null;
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
    // Unless an eject stopped it, the row has read it.
    if (item is LibraryDriveAudio) unawaited(measure(item));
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
        LibraryImported(:final asset) => await _files.peaksOf(
          asset.path,
          buckets: peakCount,
          cancelled: () => isClosed || request != _selectRequest,
        ),
        LibraryDriveAudio() => await _readingDrive(
          item,
          (stopped) => _files.peaksOf(
            item.path,
            buckets: peakCount,
            cancelled: () => isClosed || request != _selectRequest || stopped(),
          ),
        ),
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
    if (item is LibraryMixdown || item.fromDrive) return null;
    final blockers = _guards.blockers(
      GuardKind.sessionWrite,
      GuardScope.internal(item: item.key),
    );
    return blockers
        .where((o) => o.kind == GuardKind.transfer)
        .firstOrNull
        ?.purpose;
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
        LibraryImported(:final asset) => await _performance.auditionSavedAudio(
          asset.path,
          stillWanted: wanted,
        ),
        LibraryDriveAudio() =>
          await _readingDrive(
                item,
                (stopped) => _performance.auditionSavedAudio(
                  item.path,
                  stillWanted: () => wanted() && !stopped(),
                ),
              ) ??
              const AuditionStart(result: EngineResult.invalid),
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

  /// Drops why Listen did not start, once the player went on to something else.
  void dismissListenRefusal() {
    if (state.previewRefusal != null) emit(state.copyWith(clearRefusal: true));
  }

  void _endPreview() {
    _previewTimer?.cancel();
    _previewTimer = null;
    if (!isClosed) emit(state.copyWith(clearPreview: true));
  }

  /// `Copy to USB` on a recording: asks which drive when more than one can
  /// take it, then what to copy; asks for a drive when there is none, and
  /// says so when the drive is read-only.
  void askWhatToCopy() {
    if (state.export is LibraryExportRunning) return;
    _pending = null;
    _drive = null;
    _intendedDrive = null;
    _askWhatToCopy();
  }

  void _askWhatToCopy() {
    final item = state.selected;
    if (item == null) return emit(state.copyWith(clearExport: true));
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

  /// Copies the selected item to the drive as [kind]: asks which drive when
  /// more than one can take it, asks first when the name is taken, asks for a
  /// drive when there is none, says when the drive is full or read-only, and
  /// where the copy is once done. [purpose] names the copy beside the take's
  /// disabled Delete while it runs; the Storage page names the drive's lease
  /// as an export.
  Future<void> export(
    LibraryAudioExportKind kind, {
    required String purpose,
  }) async {
    final item = state.selected;
    if (item == null || state.export is LibraryExportRunning) return;
    // What to copy is asked once its drive is known.
    if (state.export is! LibraryExportChoosing) _drive = _intendedDrive = null;
    _pending = (item: item, kind: kind, purpose: purpose);
    await _run(ConflictPolicy.ask);
  }

  /// Answers `Which drive?` with the drive [generation], and goes on with the
  /// copy that asked.
  Future<void> chooseDrive(int generation) async {
    if (state.export is! LibraryExportChoosingDrive) return;
    _drive = generation;
    _intendedDrive =
        _storage.current
            .where((v) => v.generation == generation)
            .firstOrNull
            ?.fingerprint ??
        '';
    await _resume();
  }

  /// Goes on with the copy in hand: what to copy, or the copy itself.
  Future<void> _resume() async {
    if (_pending == null) {
      _askWhatToCopy();
    } else {
      await _run(ConflictPolicy.ask);
    }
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
    _drive = null;
    await _resume();
  }

  /// `Cancel`: stops a running copy at its next write (removing what it
  /// placed) or a stem render, or drops the question that was asked.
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
    generation: from.generation,
    fraction: fraction ?? from.fraction,
    cancelling: cancelling ?? from.cancelling,
  );

  /// Shows how far the running copy or render is.
  void _progress(double fraction) {
    if (isClosed) return;
    if (state.export case final LibraryExportRunning running) {
      emit(state.copyWith(export: _running(running, fraction: fraction)));
    }
  }

  /// The drive a copy of [item] goes to; null, once the state says why, when
  /// none can take it, when the chosen one is gone, or when the player has to
  /// choose one.
  RemovableVolume? _driveFor(LibraryAudioItem item) {
    final volumes = _storage.current;
    final writable = [
      for (final v in volumes)
        if (v.writable && (_drive == null || v.generation == _drive)) v,
    ];
    final asked = _drive == null ? _intendedDrive : null;
    if (writable case [final drive]
        when asked == null || drive.fingerprint == asked) {
      _drive = drive.generation;
      _intendedDrive = drive.fingerprint;
      return drive;
    }
    final readOnly =
        writable.isEmpty &&
        volumes.any(
          (v) =>
              v.status == RemovableVolumeStatus.readOnly &&
              (_drive == null || v.generation == _drive),
        );
    if (readOnly) _pending = null;
    emit(
      state.copyWith(
        export: writable.isNotEmpty
            ? LibraryExportChoosingDrive(item.key)
            : readOnly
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
          generation: drive.generation,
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
      final plan = await _planFor(
        item,
        pending.kind,
        scratch,
        onProgress: _progress,
      );
      await _storage.exportToDrive(
        plan,
        generation: drive.generation,
        policy: policy,
        purpose: WritePurpose.export,
        cancelled: () => _cancelRequested,
        onProgress: _progress,
      );
      _pending = null;
      end(
        LibraryExportDone(
          item.key,
          generation: drive.generation,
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
        final parts = _performance.listeningParts(capture);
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
      case LibraryImported() || LibraryDriveAudio():
        throw UnsupportedError('a file from a drive is not copied to one');
    }
  }

  /// Whether the take in [dir] has its stems, rendering them first when it
  /// has none ([PerformanceRepository.renderStems]).
  Future<bool> _ensureStems(
    String dir, {
    required bool Function() cancelled,
    required void Function(double fraction) onProgress,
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
  ///
  /// A take with no rendered stems renders them first, shown and cancelled
  /// as a copy is, so one waits for the other. A cancel writes no project.
  Future<void> writeProject() async {
    final item = state.selected;
    if (item is! LibraryRecording) return;
    if (state.export is LibraryExportRunning) return;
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
    final path = item.capture.path;
    // A take rendered before the lanes had stems of their own renders them
    // first (#1824); a render that fails leaves its project alone.
    final renders = !_performance.stemsRendered(path);
    if (renders) stopPreview();
    _cancelRequested = false;
    emit(
      state.copyWith(
        clearError: true,
        clearExport: !renders && _failureSeen,
        export: renders
            ? LibraryExportRunning(item.key, name: item.name, drive: null)
            : null,
        dawProjectWritten: false,
      ),
    );
    OperationGuard? writing;
    try {
      // Held until the project is written: a rename or a delete of the take
      // is refused meanwhile.
      writing = _guards.enter(
        GuardKind.sessionWrite,
        GuardScope.internal(item: path),
        purpose: 'writing a DAW project',
      );
      if (!await _ensureStems(
            path,
            cancelled: () => _cancelRequested,
            onProgress: _progress,
          ) ||
          _cancelRequested) {
        throw _cancelRequested
            ? const DriveExportCancelled()
            : StemsNotRendered(path);
      }
      // The write is short and does not stop, so Cancel is no longer offered.
      if (state.export case final LibraryExportRunning running
          when renders && !isClosed) {
        emit(state.copyWith(export: _running(running, cancelling: true)));
      }
      await _dawProject(path);
    } on DriveExportCancelled {
      if (!isClosed) emit(state.copyWith(clearExport: true));
      return;
    } on Object {
      if (isClosed) return;
      emit(
        state.copyWith(
          clearExport: renders,
          error: state.selectedKey == item.key
              ? LibraryAudioError.dawProjectFailed
              : null,
        ),
      );
      return;
    } finally {
      writing?.release();
    }
    if (isClosed) return;
    emit(
      state.copyWith(
        clearExport: renders,
        dawProjectWritten: state.selectedKey == item.key,
      ),
    );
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
        case LibraryMixdown() || LibraryImported() || LibraryDriveAudio():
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

  /// Renames [item] to [name]; it stays selected, and a
  /// search its new name does not match is cleared to keep it listed. A rename
  /// that does not go through leaves it as it was and says why in
  /// [LibraryAudioState.renameProblem].
  Future<void> renameRecording(LibraryRecording item, String name) async {
    stopPreview();
    if (performanceCaptureSlug(name) == null) {
      emit(state.copyWith(renameProblem: LibraryRenameProblem.invalid));
      return;
    }
    emit(state.copyWith(clearRenameProblem: true));
    final CaptureSummary renamed;
    try {
      renamed = await _performance.renameCapture(item.capture, name);
    } on Object catch (e) {
      if (isClosed) return;
      emit(
        state.copyWith(
          renameProblem: switch (e) {
            PerformanceNameCollision() => LibraryRenameProblem.taken,
            PerformanceCaptureBusy() ||
            GuardRefused() => LibraryRenameProblem.busy,
            _ => LibraryRenameProblem.failed,
          },
        ),
      );
      return;
    }
    _renames++;
    if (isClosed) return;
    final wasSelected = state.selectedKey == item.key;
    final next = state.copyWith(
      recordings: [
        for (final recording in state.recordings)
          if (recording.key == item.key)
            LibraryRecording(renamed)
          else
            recording,
      ],
      selectedKey: wasSelected ? renamed.path : null,
      clearExport: state.export?.key == item.key,
      clearError: true,
      dawProjectWritten: false,
    );
    emit(
      wasSelected && next.selected == null ? next.copyWith(query: '') : next,
    );
    // A waveform still being read was read under the old name.
    if (wasSelected && next.peaks == null) {
      unawaited(select(LibraryRecording(renamed)));
    }
  }

  @override
  Future<void> close() {
    stopPreview();
    _previewTimer?.cancel();
    unawaited(_volumes.cancel());
    return super.close();
  }
}
