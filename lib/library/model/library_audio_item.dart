import 'package:backing_repository/backing_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// One file the Audio tab lists.
sealed class LibraryAudioItem extends Equatable {
  const new();

  /// What identifies it in the list and the selection.
  String get key;

  /// What the player calls it.
  String get name;

  /// How long it plays.
  Duration get duration;

  /// The same in frames, at the [sampleRate] of the file.
  int get frames;

  /// The rate [frames] count at.
  int get sampleRate;

  /// The kind of file it is, as its name's ending says: `WAV` or `MP3`.
  String get format => 'WAV';

  /// Whether it is, or was, a file on a USB drive: one to use, and not to copy
  /// to USB, rename or delete here.
  bool get fromDrive => false;
}

/// A finished recording.
final class LibraryRecording extends LibraryAudioItem {
  /// Creates the item for [capture].
  const new(this.capture);

  /// The take.
  final CaptureSummary capture;

  @override
  String get key => capture.path;

  @override
  String get name => capture.name;

  @override
  Duration get duration => capture.duration;

  @override
  int get frames => capture.durationFrames;

  @override
  int get sampleRate => capture.sampleRate;

  @override
  List<Object?> get props => [capture];
}

/// A saved session's mixdown.
final class LibraryMixdown extends LibraryAudioItem {
  /// Creates the item for [session]'s [mixdown].
  const new(this.session, this.mixdown);

  /// The catalog entry.
  final SessionSummary session;

  /// Its mixdown's length and size.
  final SessionMixdown mixdown;

  @override
  String get key => 'session:${session.id}';

  @override
  String get name => session.name;

  @override
  Duration get duration => mixdown.duration;

  @override
  int get frames => mixdown.frames;

  @override
  int get sampleRate => mixdown.sampleRate;

  @override
  List<Object?> get props => [session.id, session.name, mixdown];
}

/// Selected tracks saved as one file.
final class LibrarySavedAudio extends LibraryAudioItem {
  /// Creates the item for [file].
  const new(this.file);

  /// The file.
  final SavedAudio file;

  @override
  String get key => file.path;

  @override
  String get name => file.name;

  @override
  Duration get duration => file.duration;

  @override
  int get frames => file.frames;

  @override
  int get sampleRate => file.sampleRate;

  @override
  List<Object?> get props => [file];
}

/// A file copied from a USB drive into the console.
final class LibraryImported extends LibraryAudioItem {
  /// Creates the item for [asset].
  const new(this.asset);

  /// The copy.
  final BackingAsset asset;

  @override
  String get key => asset.path;

  @override
  String get name => asset.name;

  @override
  int get frames => asset.sourceFrames;

  @override
  int get sampleRate => asset.sourceRate;

  @override
  Duration get duration => _duration(frames, sampleRate);

  @override
  String get format => _ending(name);

  @override
  bool get fromDrive => true;

  @override
  List<Object?> get props => [asset];
}

String _ending(String name) =>
    name.substring(name.lastIndexOf('.') + 1).toUpperCase();

Duration _duration(int frames, int sampleRate) => sampleRate == 0
    ? Duration.zero
    : Duration(
        microseconds: frames * Duration.microsecondsPerSecond ~/ sampleRate,
      );

/// Why a file on a drive cannot be used.
enum LibraryFileProblem {
  /// It does not play.
  unreadable,

  /// Segno does not read this kind of file.
  format,

  /// It is longer than [BackingAssetStore.longest].
  tooLong,
}

/// An audio file on a USB drive.
final class LibraryDriveAudio extends LibraryAudioItem {
  /// Creates the item for the file at [path], whose length is not read yet
  /// while [sampleRate] is 0.
  const new({
    required this.path,
    required this.generation,
    required this.drive,
    this.frames = 0,
    this.sampleRate = 0,
    this.problem,
  });

  /// Creates the item for a file just found at [path].
  factory found(
    String path, {
    required int generation,
    required String drive,
  }) => LibraryDriveAudio(
    path: path,
    generation: generation,
    drive: drive,
    problem: BackingAssetStore.playable.any(path.toLowerCase().endsWith)
        ? null
        : LibraryFileProblem.format,
  );

  /// How the names of every file that is listed end: those Segno does not
  /// read are shown, so that the player learns why they are not there to use.
  static const Set<String> listed = {
    ...BackingAssetStore.playable,
    '.aac',
    '.aif',
    '.aiff',
    '.caf',
    '.flac',
    '.m4a',
    '.ogg',
    '.opus',
    '.wma',
  };

  /// Where it is.
  final String path;

  /// The drive it is on ([RemovableVolume.generation]).
  final int generation;

  /// The drive's label; empty when it has none.
  final String drive;

  @override
  final int frames;

  @override
  final int sampleRate;

  /// Why it cannot be used, or null.
  final LibraryFileProblem? problem;

  /// Whether its length is still to be read.
  bool get unmeasured => sampleRate == 0 && problem == null;

  /// This file, [frames] long at [sampleRate].
  LibraryDriveAudio measured({required int frames, required int sampleRate}) =>
      LibraryDriveAudio(
        path: path,
        generation: generation,
        drive: drive,
        frames: frames,
        sampleRate: sampleRate,
      );

  /// This file, which cannot be used for [problem].
  LibraryDriveAudio refused(LibraryFileProblem problem) => LibraryDriveAudio(
    path: path,
    generation: generation,
    drive: drive,
    problem: problem,
  );

  @override
  String get key => path;

  @override
  String get name => path.substring(path.lastIndexOf('/') + 1);

  @override
  String get format => _ending(name);

  @override
  bool get fromDrive => true;

  @override
  Duration get duration => _duration(frames, sampleRate);

  @override
  List<Object?> get props => [
    path,
    generation,
    drive,
    frames,
    sampleRate,
    problem,
  ];
}
