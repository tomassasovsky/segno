import 'dart:async';
import 'dart:convert';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/library/application/audio_export.dart';
import 'package:storage_repository/storage_repository.dart';

part 'library_sounds_state.dart';

/// The Backups page's My sounds card (`LibBackups`): the saved sounds on the
/// drive, read from `Segno/Sounds/<name>.json`, and `Copy N to USB`, which
/// writes the console's saved sounds there.
///
/// Adding the drive's sounds into My sounds is `FxPresetsCubit.addFromDrive`,
/// the saved list's one owner; the view asks about a name already there
/// first.
class LibrarySoundsCubit({required final StorageRepository _storage})
    extends Cubit<LibrarySoundsState> {
  /// Creates the cubit; [watchDrives] starts reading.
  this : super(const LibrarySoundsState());

  /// The file extension of a sound on the drive.
  static const String extension = '.json';

  StreamSubscription<List<RemovableVolume>>? _volumes;

  /// The drive a copy in hand is writing, or null with none: one copy at a
  /// time, and its result is shown only on that drive.
  int? _copyingOn;

  /// Counts the readings: only the last one asked for is shown.
  int _reading = 0;

  /// Reads the drive now and again whenever a drive comes or goes.
  void watchDrives() {
    _volumes ??= _storage.volumes.listen((_) => unawaited(readDrive()));
    unawaited(readDrive());
  }

  /// Reads the sounds on the readable drive (none without one). Another drive
  /// is shown at once, and its sounds when they are read.
  Future<void> readDrive() async {
    if (isClosed) return;
    final reading = ++_reading;
    final drive = _storage.current.where((v) => v.readable).firstOrNull;
    if (drive == null) {
      emit(const LibrarySoundsState());
      return;
    }
    final another = drive.generation != state.drive;
    emit(
      state.copyWith(
        drive: drive.generation,
        // A copy's result belongs to the drive it was written to; a copy
        // still writing keeps Copy disabled whatever drive is shown.
        copy: _copyingOn != null
            ? LibrarySoundsCopy.copying
            : another
            ? LibrarySoundsCopy.idle
            : null,
        writable: drive.status == RemovableVolumeStatus.mounted,
        onDrive: another ? const [] : null,
      ),
    );
    final texts = await _storage.readDriveTexts(
      drive.generation,
      AudioExportFolders.sounds,
      extension: extension,
    );
    if (isClosed || reading != _reading) return;
    final sounds = <FxUserPreset>[];
    for (final text in texts.values) {
      try {
        if (FxUserPreset.fromJson(jsonDecode(text)) case final preset?) {
          sounds.add(preset);
        }
        // A file that is not a sound (bad JSON, a wrong type in it) is
        // skipped; the others still show.
      } on Object {
        continue;
      }
    }
    sounds.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    emit(state.copyWith(onDrive: sounds));
  }

  /// `Copy N to USB`: writes each of [sounds] to the drive as
  /// `Segno/Sounds/<name>.json`, replacing a file of the same name.
  Future<void> copyToDrive(List<FxUserPreset> sounds) async {
    final drive = state.drive;
    if (drive == null || !state.writable || sounds.isEmpty) return;
    if (_copyingOn != null) return;
    _copyingOn = drive;
    emit(state.copyWith(copy: LibrarySoundsCopy.copying));
    var outcome = LibrarySoundsCopy.copied;
    final files = _files(sounds);
    try {
      await _storage.writeDriveTexts(
        drive,
        AudioExportFolders.sounds,
        files,
        extension: extension,
      );
    } on StorageBusy {
      outcome = LibrarySoundsCopy.busy;
    } on StorageFailure {
      outcome = LibrarySoundsCopy.failed;
    } on GuardRefused {
      outcome = LibrarySoundsCopy.busy;
    } finally {
      _copyingOn = null;
    }
    if (isClosed) return;
    // Another drive came meanwhile: this copy's result is not about it.
    emit(
      state.drive == drive
          ? state.copyWith(copy: outcome, copied: files.length)
          : state.copyWith(copy: LibrarySoundsCopy.idle),
    );
    await readDrive();
  }

  /// Each of [sounds] under its own file name. Names the drive cannot tell
  /// apart (`A:B` and `A/B`, or a case difference on FAT) get ` (2)`,
  /// ` (3)`..., so every sound is written.
  static Map<String, String> _files(List<FxUserPreset> sounds) {
    final taken = <String>{};
    final files = <String, String>{};
    for (final sound in sounds) {
      final base = driveSafeName(sound.name);
      var name = base;
      for (var n = 2; !taken.add(name.toLowerCase()); n++) {
        name = '$base ($n)';
      }
      files[name] = jsonEncode(sound.toJson());
    }
    return files;
  }

  @override
  Future<void> close() async {
    await _volumes?.cancel();
    await super.close();
  }
}
