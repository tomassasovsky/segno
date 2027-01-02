import 'package:backing_repository/backing_repository.dart';
import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/application/keep_drive_audio.dart';
import 'package:segno/library/application/library_audio_file.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'library_loop_state.dart';

/// `Use in loop` in Library > Audio (SEG-225): loads the selected file into an
/// empty track, stopped. A file on a drive is copied into the console first,
/// and kept.
///
/// One for the app: it goes on when the Library closes, and a Library opened
/// again shows it.
class LibraryLoopCubit({
  required final LooperRepository _looper,
  required final PerformanceRepository _performance,
  required final SessionRepository _sessions,
  required final StorageRepository _storage,
  required final BackingAssetStore _files,
  required final GuardRegistry _guards,
}) extends Cubit<LibraryLoopState> {
  /// Creates a [LibraryLoopCubit].
  this : super(const LibraryLoopIdle());

  /// Loads [item] into the empty [track] with [timing]. One at a time.
  Future<void> load(
    LibraryAudioItem item, {
    required int track,
    required TrackImportTiming timing,
  }) async {
    if (state is LibraryLoopLoading) return;
    emit(
      LibraryLoopLoading(
        item.key,
        track: track,
        name: item.name,
        drive: item is LibraryDriveAudio ? item.drive : null,
      ),
    );
    LibraryLoopState end;
    OperationGuard? guard;
    try {
      // A take in parts has no one file. It is hours long: no loop holds it.
      if (item is LibraryRecording && item.capture.masterParts.length != 1) {
        end = LibraryLoopFailed(item.key, track: track);
      } else {
        final (:held, :path) = await libraryAudioFile(
          item,
          performance: _performance,
          sessions: _sessions,
        );
        // An opening session replaces the tracks.
        final opening = _guards.active
            .where((o) => o.kind == GuardKind.sessionApply)
            .toList();
        if (opening.isNotEmpty) {
          throw GuardRefused(wants: GuardKind.sessionWrite, blockers: opening);
        }
        // Held until the file is on its track: its rename or delete waits,
        // and so does opening another session, whose track it would take.
        guard = _guards.enter(
          GuardKind.sessionWrite,
          GuardScope.internal(item: held),
          purpose: 'loading into a track',
        );
        final kept = item is LibraryDriveAudio ? await _keep(item) : path;
        end = kept == null
            ? const LibraryLoopIdle()
            : await _import(item, kept, track: track, timing: timing);
      }
    } on GuardRefused {
      end = LibraryLoopFailed(item.key, track: track);
    } on StorageFailure catch (failure) {
      end = LibraryLoopFailed(
        item.key,
        track: track,
        noSpace: failure is StorageFull,
        lostDrive: failure is StorageVolumeLost && item is LibraryDriveAudio
            ? item.drive
            : null,
      );
    } on BackingFailure {
      end = LibraryLoopFailed(item.key, track: track);
    } on Object catch (error, stackTrace) {
      addError(error, stackTrace);
      end = LibraryLoopFailed(item.key, track: track);
    } finally {
      guard?.release();
    }
    if (!isClosed) emit(end);
  }

  bool get _cancelled =>
      isClosed ||
      switch (state) {
        LibraryLoopLoading(:final cancelling) => cancelling,
        _ => false,
      };

  void _onProgress(double fraction) {
    if (isClosed) return;
    if (state case final LibraryLoopLoading loading) {
      emit(loading.copyWith(fraction: fraction));
    }
  }

  /// Copies [item] into the console and returns where it is there, or null
  /// when it was cancelled.
  Future<String?> _keep(LibraryDriveAudio item) async {
    final kept = await keepDriveAudio(
      item,
      storage: _storage,
      files: _files,
      onProgress: _onProgress,
      cancelled: () => _cancelled,
    );
    if (kept == null || isClosed) return null;
    if (state case final LibraryLoopLoading loading) emit(loading.copied());
    return kept.path;
  }

  Future<LibraryLoopState> _import(
    LibraryAudioItem item,
    String path, {
    required int track,
    required TrackImportTiming timing,
  }) async {
    final outcome = await _looper.importIntoTrack(
      TrackImportFile(
        path: path,
        sampleRate: item.sampleRate,
        frames: item.frames,
      ),
      timing,
      track: track,
      cancelled: () => _cancelled,
      onProgress: _onProgress,
    );
    return switch (outcome) {
      TrackImportLanded() => LibraryLoopLoaded(item.key, track: track),
      TrackImportCancelled() => const LibraryLoopIdle(),
      TrackImportRefused(:final refusal) => LibraryLoopFailed(
        item.key,
        track: track,
        trackTaken: refusal == TrackImportRefusal.trackNotEmpty,
      ),
      TrackImportFailed() => LibraryLoopFailed(item.key, track: track),
    };
  }

  /// Stops the load. One whose audio is already on its way to the track still
  /// lands, and the state says so.
  void cancel() {
    if (state case final LibraryLoopLoading loading) {
      emit(loading.copyWith(cancelling: true));
    }
  }

  /// Drops how the last load ended when it was [key]'s: on `Done`, or as the
  /// selection leaves that file. One that ended while another was selected
  /// stays to be read, except one that lost its drive, which was said there:
  /// any [key], or none, drops that.
  void dismiss(String? key) {
    final ended = switch (state) {
      LibraryLoopLoaded(:final key) || LibraryLoopFailed(:final key) => key,
      _ => null,
    };
    if (ended == null) return;
    if (ended == key || state.lostDrive != null) {
      emit(const LibraryLoopIdle());
    }
  }
}
