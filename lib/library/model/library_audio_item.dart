import 'package:equatable/equatable.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:session_repository/session_repository.dart';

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
