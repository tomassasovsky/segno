import 'package:backing_repository/backing_repository.dart';
import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/library/application/audio_export.dart';
import 'package:segno/library/application/keep_drive_audio.dart';
import 'package:segno/library/application/library_audio_file.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'library_backing_state.dart';

/// `Use as backing` in Library > Audio (SEG-60): copies the selected file
/// into the backing player's own store, adds it to the session's backing
/// files and loads it, stopped.
///
/// One for the app: it goes on when the Library closes, and a Library opened
/// again shows it.
class LibraryBackingCubit({
  required final BackingPlayer _player,
  required final PerformanceRepository _performance,
  required final SessionRepository _sessions,
  required final StorageRepository _storage,
  required final BackingAssetStore _files,
  required final GuardRegistry _guards,
}) extends Cubit<LibraryBackingState> {
  /// Creates a [LibraryBackingCubit].
  this : super(const LibraryBackingIdle());

  /// The backing file that plays now, which `Use as backing` would stop;
  /// null when none does.
  // A getter that only reads the player; the lint takes it for a method.
  // ignore: prefer_void_public_cubit_methods
  BackingItem? get playing {
    final backing = _player.state;
    return backing.player.playing ? backing.loaded : null;
  }

  /// Uses [item] as backing. A file that plays is stopped for it only when
  /// it is [replacing], the performer's answer; otherwise [item] is added and
  /// left unloaded.
  Future<void> use(LibraryAudioItem item, {String? replacing}) async {
    if (state is LibraryBackingRunning) return;
    if (item.duration > BackingAssetStore.longest) {
      emit(LibraryBackingFailed(item.key, BackingFailureReason.tooLong));
      return;
    }
    // A take in parts has no one file to play.
    if (item is LibraryRecording && item.capture.masterParts.length != 1) {
      emit(LibraryBackingFailed(item.key, BackingFailureReason.unsupported));
      return;
    }
    emit(LibraryBackingRunning(item.key, name: item.name));
    LibraryBackingState end;
    OperationGuard? guard;
    try {
      // A recording plays as it is listened to: the backing level is one for
      // every file, and most of them are songs.
      final (:held, :path) = await libraryAudioFile(
        item,
        performance: _performance,
        sessions: _sessions,
      );
      // An opening session replaces the backing files.
      final opening = _guards.active.where(
        (o) => o.kind == GuardKind.sessionApply,
      );
      if (opening.isNotEmpty) {
        throw GuardRefused(
          wants: GuardKind.sessionWrite,
          blockers: opening.toList(),
        );
      }
      // Held until the file is loaded: its rename or delete waits, and so
      // does opening another session, whose backing it would join.
      guard = _guards.enter(
        GuardKind.sessionWrite,
        GuardScope.internal(item: held),
        purpose: 'adding to Backing',
      );
      final asset = switch (item) {
        LibraryDriveAudio() => await keepDriveAudio(
          item,
          storage: _storage,
          files: _files,
          cancelled: () => isClosed,
        ),
        // It is among the backing files already.
        LibraryImported(:final asset) => asset,
        _ => await _player.importFile(
          path,
          name: '${driveSafeName(item.name)}.wav',
        ),
      };
      end = asset == null
          ? const LibraryBackingIdle()
          : await _load(item.key, asset, replacing: replacing);
    } on GuardRefused {
      end = LibraryBackingFailed(item.key, BackingFailureReason.busy);
    } on StorageFailure catch (failure) {
      end = LibraryBackingFailed(
        item.key,
        failure is StorageBusy
            ? BackingFailureReason.busy
            : BackingFailureReason.storage,
        lostDrive: failure is StorageVolumeLost && item is LibraryDriveAudio
            ? item.drive
            : null,
      );
    } on BackingFailure catch (failure) {
      end = LibraryBackingFailed(item.key, failure.reason);
    } on Object {
      end = LibraryBackingFailed(item.key, BackingFailureReason.missing);
    } finally {
      guard?.release();
    }
    if (!isClosed) emit(end);
  }

  Future<LibraryBackingState> _load(
    String key,
    BackingAsset asset, {
    required String? replacing,
  }) async {
    final failures = _player.state.failureCount;
    final outcome = await _player.useAsBacking(asset, replacing: replacing);
    if (outcome == UseAsBackingOutcome.needsConfirm) {
      // A file began to play during the copy; it is left alone.
      await _player.addToPrepared(asset, select: false);
    }
    final now = _player.state;
    if (outcome == UseAsBackingOutcome.refused &&
        now.failureCount != failures) {
      return LibraryBackingFailed(key, now.failure!.reason, added: true);
    }
    // Play on it while it loads takes the load over.
    return LibraryBackingDone(
      key,
      loaded:
          outcome == UseAsBackingOutcome.loaded ||
          now.loaded?.digest == asset.digest ||
          now.player.loading == asset.digest,
    );
  }

  /// Drops how the last one ended when it was [key]'s, as the selection
  /// leaves that file. One that ended while another was selected stays to be
  /// read, except one that lost its drive, which was said there: any
  /// [key], or none, drops that.
  void dismiss(String? key) {
    final ended = switch (state) {
      LibraryBackingDone(:final key) || LibraryBackingFailed(:final key) => key,
      _ => null,
    };
    if (ended == null) return;
    if (ended == key || state.lostDrive != null) {
      emit(const LibraryBackingIdle());
    }
  }
}
