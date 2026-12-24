import 'package:equatable/equatable.dart';
import 'package:session_repository/src/models/session.dart';

/// What is wrong with a recording a session names.
enum AudioProblem {
  /// Its file is not there.
  missing,

  /// Its file is there and does not hold what was recorded, or cannot be
  /// read.
  damaged,
}

/// One place a session plays a recording from.
class AudioPlace extends Equatable {
  /// Creates an [AudioPlace].
  const new({
    required this.channel,
    required this.lane,
    required this.layer,
    this.heard = false,
  });

  /// The track.
  final int channel;

  /// Its lane.
  final int lane;

  /// The layer, counted from the first one recorded (0), those that Undo and
  /// Redo bring back included.
  final int layer;

  /// Whether it is the layer's heard image rather than its clean take.
  final bool heard;

  @override
  List<Object?> get props => [channel, lane, layer, heard];
}

/// A recording that stops a session from opening: one per recording, however
/// many layers play it.
class AudioToRepair extends Equatable {
  /// Creates an [AudioToRepair].
  const new({
    required this.problem,
    required this.identity,
    required this.files,
    required this.places,
  });

  /// What is wrong with it.
  final AudioProblem problem;

  /// What the recording is, or null when the session was saved before
  /// identities were (SEG-58): no copy of it can then be checked.
  final SessionAudioIdentity? identity;

  /// The files of the bundle that should hold it and do not, relative to it.
  final List<String> files;

  /// Every place the session plays it from.
  final List<AudioPlace> places;

  @override
  List<Object?> get props => [problem, identity, files, places];
}

/// An intact copy of a recording, found by what it holds.
class AudioCopy extends Equatable {
  /// Creates an [AudioCopy].
  const new({
    required this.path,
    required this.sessionName,
    required this.onDrive,
  });

  /// The file.
  final String path;

  /// The session or backup it was found in; null for a save that never
  /// finished.
  final String? sessionName;

  /// Whether it is on a drive rather than on Internal.
  final bool onDrive;

  @override
  List<Object?> get props => [path, sessionName, onDrive];
}

/// What a session plays without recordings that are lost, by track channel
/// (SEG-58). A track in neither list plays what it did.
class SessionWithoutAudio extends Equatable {
  /// Creates a [SessionWithoutAudio].
  const new({required this.empty, required this.less});

  /// The tracks with nothing left to play.
  final List<int> empty;

  /// The tracks that play without a lane or without their last overdubs.
  final List<int> less;

  @override
  List<Object?> get props => [empty, less];
}
