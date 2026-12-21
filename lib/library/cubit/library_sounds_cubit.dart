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

  /// Reads the drive now and again whenever a drive comes or goes.
  void watchDrives() {
    _volumes ??= _storage.volumes.listen((_) => readDrive());
    readDrive();
  }

  /// Reads the sounds on the readable drive (none without one).
  void readDrive() {
    if (isClosed) return;
    final drive = _storage.current.where((v) => v.readable).firstOrNull;
    if (drive == null) {
      emit(const LibrarySoundsState());
      return;
    }
    final texts = _storage.readDriveTexts(
      drive.generation,
      AudioExportFolders.sounds,
      extension: extension,
    );
    final sounds = <FxUserPreset>[];
    for (final text in texts.values) {
      try {
        if (FxUserPreset.fromJson(jsonDecode(text)) case final preset?) {
          sounds.add(preset);
        }
      } on FormatException {
        continue;
      }
    }
    sounds.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    emit(
      state.copyWith(
        drive: drive.generation,
        writable: drive.status == RemovableVolumeStatus.mounted,
        onDrive: sounds,
      ),
    );
  }

  /// `Copy N to USB`: writes each of [sounds] to the drive as
  /// `Segno/Sounds/<name>.json`, replacing a file of the same name.
  Future<void> copyToDrive(List<FxUserPreset> sounds) async {
    final drive = state.drive;
    if (drive == null || !state.writable || sounds.isEmpty) return;
    if (state.copy == LibrarySoundsCopy.copying) return;
    emit(state.copyWith(copy: LibrarySoundsCopy.copying));
    var outcome = LibrarySoundsCopy.copied;
    try {
      await _storage.writeDriveTexts(drive, AudioExportFolders.sounds, {
        for (final sound in sounds)
          driveSafeName(sound.name): jsonEncode(sound.toJson()),
      }, extension: extension);
    } on StorageBusy {
      outcome = LibrarySoundsCopy.busy;
    } on StorageFailure {
      outcome = LibrarySoundsCopy.failed;
    } on GuardRefused {
      outcome = LibrarySoundsCopy.busy;
    }
    if (isClosed) return;
    emit(state.copyWith(copy: outcome));
    readDrive();
  }

  @override
  Future<void> close() async {
    await _volumes?.cancel();
    await super.close();
  }
}
