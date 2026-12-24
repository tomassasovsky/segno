import 'package:session_repository/session_repository.dart';

/// Typed failures a session load can raise, so callers can present a
/// human-readable, localized message instead of a raw `toString()`.
///
/// These are the recoverable, user-facing refusals (the engine is fine; the
/// chosen bundle simply can't be loaded as-is). Lower-level I/O failures and
/// engine errors surface as their native exception types.
sealed class SessionException implements Exception {
  const new();
}

/// The session was recorded at a sample rate that differs from the running
/// device's. Loading its raw stems would play them back at the wrong pitch
/// (there is no resampling), so [SessionRepository.read] refuses.
class SessionSampleRateMismatch extends SessionException {
  /// Creates a [SessionSampleRateMismatch].
  const new({required this.sessionRate, required this.deviceRate});

  /// The sample rate the session was recorded at, in Hz.
  final int sessionRate;

  /// The running device's sample rate, in Hz.
  final int deviceRate;

  @override
  String toString() =>
      'session sample rate $sessionRate Hz does not match the device rate '
      '$deviceRate Hz';
}

/// The session manifest declares schema [version], newer than the schema
/// [supported] this build reads and converts to. [Session.fromJson] alone
/// also refuses an older schema this way; opening a bundle converts those.
class SessionUnsupportedVersion extends SessionException {
  /// Creates a [SessionUnsupportedVersion].
  const new({required this.version, required this.supported});

  /// The manifest's declared schema version.
  final int version;

  /// The only schema version this build can read.
  final int supported;

  @override
  String toString() =>
      'unsupported session version $version (requires $supported)';
}

/// The manifest was written by an older schema this build cannot convert:
/// one older than [oldestConvertibleSessionVersion], or one whose conversion
/// failed. The bundle is left exactly as it was.
class SessionUnconvertible extends SessionException {
  /// Creates a [SessionUnconvertible].
  const new({required this.version, required this.reason});

  /// The manifest's declared schema version.
  final int version;

  /// What stopped the conversion.
  final String reason;

  @override
  String toString() => 'session schema $version cannot be converted: $reason';
}

/// A track lane's audio history is structurally invalid (#1164): its stored
/// counts disagree with its entries, the engine could not hold the entries
/// (`TrackHistory.malformation`), its layer list is not one image per
/// image-bearing entry plus the live buffer (`TrackHistory.imageCount`), or
/// two lanes of one track carry different histories. A corrupt or foreign
/// bundle fails loudly on load rather than mid-apply.
class SessionCorruptLayers extends SessionException {
  /// Creates a [SessionCorruptLayers].
  const new({required this.channel, required this.lane, required this.reason});

  /// Track channel of the offending lane.
  final int channel;

  /// Lane index of the offending lane.
  final int lane;

  /// A short description of what was wrong.
  final String reason;

  @override
  String toString() =>
      'session track $channel lane $lane has a corrupt layer stack: $reason';
}

/// Recordings the session names are missing from its bundle, or are not what
/// was recorded (SEG-58). Nothing was opened or changed; an intact copy of
/// each lets it open ([SessionRepository.repairAudio]).
class SessionAudioDamaged extends SessionException {
  /// Creates a [SessionAudioDamaged].
  const new(this.recordings);

  /// Each recording, with the places that play it.
  final List<AudioToRepair> recordings;

  @override
  String toString() {
    final files = [
      for (final r in recordings) '${r.files.first} ${r.problem.name}',
    ];
    return 'recordings missing or damaged: ${files.join(', ')}';
  }
}

/// The copy chosen for [recording] is gone or no longer intact. The session
/// was left as it was.
class SessionCopyLost extends SessionException {
  /// Creates a [SessionCopyLost].
  const new(this.recording);

  /// The recording that still needs a copy.
  final AudioToRepair recording;

  @override
  String toString() => 'the copy of ${recording.files.first} is gone';
}

/// A track's saved length does not fit the session's looper mode: a quarter
/// of the base in Sync or Band, which the engine no longer records
/// (SEG-200). The bundle is left exactly as it was.
class SessionModeMismatch extends SessionException {
  /// Creates a [SessionModeMismatch].
  const new({required this.channel, required this.reason});

  /// Track channel of the offending track.
  final int channel;

  /// A short description of what does not fit.
  final String reason;

  @override
  String toString() =>
      'session track $channel does not fit its looper mode: $reason';
}

/// A save-as, rename, duplicate or new folder targeted a name another session
/// or folder already carries (compared case-sensitively on the sanitized
/// [slug], as on the appliance's case-sensitive file system). The catalog
/// never silently overwrites, so the caller must pick another name.
class SessionNameCollision extends SessionException {
  /// Creates a [SessionNameCollision] for the colliding [slug].
  const new({required this.slug, this.folder = false});

  /// The sanitized name that already exists.
  final String slug;

  /// Whether a folder was to have the name, rather than a session.
  final bool folder;

  @override
  String toString() => 'a session named "$slug" already exists';
}

/// A folder delete targeted a folder that still holds sessions or an
/// interrupted save. Move or delete them first; the catalog never removes
/// audio as a side effect.
class SessionFolderNotEmpty extends SessionException {
  /// Creates a [SessionFolderNotEmpty] for [folder].
  const new({required this.folder});

  /// The folder that still holds sessions.
  final String folder;

  @override
  String toString() => 'folder "$folder" still holds sessions';
}
