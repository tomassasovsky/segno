part of 'library_cubit.dart';

/// The Library's sections, the topbar's crumb tabs.
enum LibrarySection {
  /// Saved sessions (pen 19/01).
  sessions,

  /// The setlists: sessions in the order they are played (SEG-309).
  setlists,

  /// Recordings and session mixdowns (pen 18/01, #1178 Part 7).
  audio,
}

/// Which storage the Library is browsing.
enum LibraryLocation {
  /// The appliance's own sessions root.
  internal,

  /// A removable drive.
  usb,
}

/// The folder chip the session list is filtered by: `All`, `Unfiled` (the
/// sessions directly under the root) or one named folder.
sealed class LibraryFolderFilter extends Equatable {
  const new();

  /// Whether [summary] passes this filter.
  bool admits(SessionSummary summary);
}

/// Every session.
final class AllSessions extends LibraryFolderFilter {
  /// Creates the `All` filter.
  const new();

  @override
  bool admits(SessionSummary summary) => true;

  @override
  List<Object?> get props => const [];
}

/// The sessions directly under the root.
final class UnfiledSessions extends LibraryFolderFilter {
  /// Creates the `Unfiled` filter.
  const new();

  @override
  bool admits(SessionSummary summary) => summary.folder == null;

  @override
  List<Object?> get props => const [];
}

/// The sessions in [folder].
final class FolderSessions extends LibraryFolderFilter {
  /// Creates the filter for [folder].
  const new(this.folder);

  /// The folder's directory name.
  final String folder;

  @override
  bool admits(SessionSummary summary) => summary.folder == folder;

  @override
  List<Object?> get props => [folder];
}

/// Why the selected session's preview could not be read.
enum LibraryPreviewError {
  /// Saved by a newer build.
  unsupportedVersion,

  /// Saved by an older build in a form this one cannot convert.
  unconvertible,

  /// The manifest or its layers do not decode.
  unreadable,
}

/// A preview playing through Listen (plan D10).
class LibraryListen extends Equatable {
  /// Creates the Listen state for session [id].
  const new({
    required this.id,
    required this.frames,
    this.position = 0,
    this.truncated = false,
    this.sampleRate = 0,
    this.starting = false,
  });

  /// The session whose preview plays.
  final SessionId id;

  /// The preview's length in frames.
  final int frames;

  /// Frames of it played.
  final int position;

  /// Whether only the first two minutes of a longer preview play.
  final bool truncated;

  /// The engine's rate, which [frames] and [position] count at (the decoder
  /// converts the session's own rate to it).
  final int sampleRate;

  /// Whether the preview is still decoding: Listen was pressed and the start
  /// has not landed. Pressing again withdraws it.
  final bool starting;

  @override
  List<Object?> get props => [
    id,
    frames,
    position,
    truncated,
    sampleRate,
    starting,
  ];
}

/// Why a backup stopped or could not start (pen 34 `Retry an interrupted
/// copy`). Every one of them leaves the drive and the session as they were.
enum LibraryBackupProblem {
  /// No writable drive is plugged in.
  noDrive,

  /// The drive went away during the copy.
  driveLost,

  /// The drive has too little room for the session.
  full,

  /// The drive is mounted read-only.
  readOnly,

  /// A file of the session is larger than the drive's filesystem holds (a
  /// FAT32 drive holds no file of 4 GiB or more, #1794). Nothing was
  /// written.
  tooLargeForDrive,

  /// Another operation forbids a copy now (the guard table).
  busy,

  /// Another write error.
  failed,
}

/// A `Back up to USB` in front of the player (pen section 34).
sealed class LibraryBackup extends Equatable {
  const new({required this.id, required this.name});

  /// The session being backed up.
  final SessionId id;

  /// Its name.
  final String name;
}

/// Copying: the inline progress with `Cancel`.
final class LibraryBackupRunning extends LibraryBackup {
  /// Creates the running backup of [id].
  const new({
    required super.id,
    required super.name,
    required this.generation,
    this.fraction = 0,
  });

  /// Which drive it goes to ([RemovableVolume.generation]).
  final int generation;

  /// The share of its bytes copied.
  final double fraction;

  @override
  List<Object?> get props => [id, name, generation, fraction];
}

/// Two or more drives can take it: which one is being asked.
final class LibraryBackupChoosingDrive extends LibraryBackup {
  /// Creates the question for [id].
  const new({required super.id, required super.name});

  @override
  List<Object?> get props => [id, name];
}

/// The drive already holds a backup of this session: `Keep both` or
/// `Replace`.
final class LibraryBackupConflict extends LibraryBackup {
  /// Creates the conflict for [id].
  const new({required super.id, required super.name});

  @override
  List<Object?> get props => [id, name];
}

/// Stopped or refused, with nothing changed: `Cancel` or `Retry`.
final class LibraryBackupInterrupted extends LibraryBackup {
  /// Creates the interruption of [id] for [problem].
  const new({
    required super.id,
    required super.name,
    required this.problem,
    this.blockedBy,
  });

  /// What stopped it.
  final LibraryBackupProblem problem;

  /// For [LibraryBackupProblem.busy]: what refused it.
  final GuardKind? blockedBy;

  @override
  List<Object?> get props => [id, name, problem, blockedBy];
}

/// The backup landed on the drive.
final class LibraryBackupDone extends LibraryBackup {
  /// Creates the done state for [id].
  const new({required super.id, required super.name, required this.generation});

  /// Which drive it is on ([RemovableVolume.generation]).
  final int generation;

  @override
  List<Object?> get props => [id, name, generation];
}

/// Why `Restore to Library` failed.
enum LibraryRestoreError {
  /// Another operation forbids a write now.
  busy,

  /// The backup could not be read or copied; nothing was added.
  failed,
}

/// The Library's browsing state: location, search, folder chip, selection and
/// the selected session's preview, the drives the port reports, and the
/// footswitch's return-to-Tracks request.
///
/// The catalog itself (the rows and the current session) stays on
/// `SessionCubit`, its one owner; the page reads both.
class LibraryState extends Equatable {
  /// Creates a [LibraryState].
  const new({
    this.section = LibrarySection.sessions,
    this.location = LibraryLocation.internal,
    this.query = '',
    this.folderFilter = const AllSessions(),
    this.selectedId,
    this.preview,
    this.previewError,
    this.volumes = const [],
    this.dismissalRequested = false,
    this.listen,
    this.listenRefusal,
    this.peaks = const {},
    this.backup,
    this.backups = const [],
    this.selectedBackup,
    this.restoring,
    this.restoreError,
    this.restoreBlockedBy,
    this.restoredId,
    this.driveFreeBytes,
    this.backupsDrive,
  });

  /// The section on screen.
  final LibrarySection section;

  /// Internal or USB.
  final LibraryLocation location;

  /// The search text; empty lists every session.
  final String query;

  /// The folder chip that is down.
  final LibraryFolderFilter folderFilter;

  /// The selected session, or null when none is.
  final SessionId? selectedId;

  /// The selected session's preview, once read.
  final SessionPreview? preview;

  /// Why the selected session could not be previewed, when it could not.
  final LibraryPreviewError? previewError;

  /// The removable drives the port reports.
  final List<RemovableVolume> volumes;

  /// A footswitch asked the Library to return to Tracks; set once.
  final bool dismissalRequested;

  /// The preview playing through Listen, or null.
  final LibraryListen? listen;

  /// Why the last Listen did not start, until the next Listen or selection.
  final LibraryListenRefusal? listenRefusal;

  /// The selected session's lane peaks by channel, for the tracks whose live
  /// layer read (plan D11); a track missing here draws its length only.
  final Map<int, List<double>> peaks;

  /// This state without Listen, for a view that does not draw its progress:
  /// selecting it keeps the 100 ms progress ticks from rebuilding that view.
  LibraryState get withoutListen => copyWith(clearListen: true);

  /// The `Back up to USB` in front of the player, or null.
  final LibraryBackup? backup;

  /// The backups on the readable drive, newest first.
  final List<SessionSummary> backups;

  /// The selected backup's directory name on the drive.
  final String? selectedBackup;

  /// The name of the backup a running `Restore to Library` copies, or null
  /// when none runs.
  final String? restoring;

  /// Why the last `Restore to Library` failed.
  final LibraryRestoreError? restoreError;

  /// What refused it, on [LibraryRestoreError.busy].
  final GuardKind? restoreBlockedBy;

  /// The session the last `Restore to Library` added.
  final SessionId? restoredId;

  /// The readable drive's free space, once measured; null before, or when
  /// it cannot be measured.
  final int? driveFreeBytes;

  /// The drive whose backups the player looks at, by its
  /// [RemovableVolume.generation]: the one chosen, or the one the last backup
  /// went to; null before either.
  final int? backupsDrive;

  /// The drives whose backups can be read.
  List<RemovableVolume> get readableVolumes => [
    for (final v in volumes)
      if (v.readable) v,
  ];

  /// The drive whose backups show: [backupsDrive], else the first; null when
  /// none is readable.
  RemovableVolume? get backupsVolume =>
      readableVolumes.where((v) => v.generation == backupsDrive).firstOrNull ??
      readableVolumes.firstOrNull;

  /// Whether a drive is mounted and readable.
  bool get hasReadableVolume => volumes.any((v) => v.readable);

  /// A drive that is plugged in but cannot be read (an unsupported
  /// filesystem or a failed mount), or null.
  RemovableVolume? get unusableVolume => volumes
      .where(
        (v) =>
            v.status == RemovableVolumeStatus.unsupported ||
            v.status == RemovableVolumeStatus.mountFailed,
      )
      .firstOrNull;

  /// The rows of [all] that pass the folder chip and the search (a
  /// case-insensitive substring of the name), in catalog order.
  List<SessionSummary> filter(List<SessionSummary> all) {
    final needle = query.trim().toLowerCase();
    return [
      for (final summary in all)
        if (folderFilter.admits(summary) &&
            (needle.isEmpty || summary.name.toLowerCase().contains(needle)))
          summary,
    ];
  }

  /// Returns a copy for the next emit. A new selection replaces the preview
  /// fields as a set, so they are passed together; [clearPreview] drops
  /// them while a read is in flight.
  LibraryState copyWith({
    LibrarySection? section,
    LibraryLocation? location,
    String? query,
    LibraryFolderFilter? folderFilter,
    SessionId? selectedId,
    SessionPreview? preview,
    LibraryPreviewError? previewError,
    List<RemovableVolume>? volumes,
    bool? dismissalRequested,
    LibraryListen? listen,
    LibraryListenRefusal? listenRefusal,
    Map<int, List<double>>? peaks,
    LibraryBackup? backup,
    List<SessionSummary>? backups,
    String? selectedBackup,
    String? restoring,
    LibraryRestoreError? restoreError,
    GuardKind? restoreBlockedBy,
    SessionId? restoredId,
    int? driveFreeBytes,
    int? backupsDrive,
    bool clearDriveFreeBytes = false,
    bool clearBackup = false,
    bool clearSelectedBackup = false,
    bool clearRestoring = false,
    bool clearRestoreError = false,
    bool clearPreview = false,
    bool clearListen = false,
    bool clearListenRefusal = false,
  }) => LibraryState(
    section: section ?? this.section,
    location: location ?? this.location,
    query: query ?? this.query,
    folderFilter: folderFilter ?? this.folderFilter,
    selectedId: selectedId ?? this.selectedId,
    preview: clearPreview ? null : (preview ?? this.preview),
    previewError: clearPreview ? null : (previewError ?? this.previewError),
    volumes: volumes ?? this.volumes,
    dismissalRequested: dismissalRequested ?? this.dismissalRequested,
    listen: clearListen ? null : (listen ?? this.listen),
    listenRefusal: clearListenRefusal
        ? null
        : (listenRefusal ?? this.listenRefusal),
    peaks: clearPreview ? const {} : (peaks ?? this.peaks),
    backup: clearBackup ? null : (backup ?? this.backup),
    backups: backups ?? this.backups,
    selectedBackup: clearSelectedBackup
        ? null
        : (selectedBackup ?? this.selectedBackup),
    restoring: clearRestoring ? null : (restoring ?? this.restoring),
    restoreError: clearRestoreError
        ? null
        : (restoreError ?? this.restoreError),
    restoreBlockedBy: clearRestoreError
        ? null
        : (restoreBlockedBy ?? this.restoreBlockedBy),
    restoredId: restoredId ?? this.restoredId,
    driveFreeBytes: clearDriveFreeBytes
        ? null
        : (driveFreeBytes ?? this.driveFreeBytes),
    backupsDrive: backupsDrive ?? this.backupsDrive,
  );

  @override
  List<Object?> get props => [
    section,
    location,
    query,
    folderFilter,
    selectedId,
    preview,
    previewError,
    volumes,
    dismissalRequested,
    listen,
    listenRefusal,
    peaks,
    backup,
    backups,
    selectedBackup,
    restoring,
    restoreError,
    restoreBlockedBy,
    restoredId,
    driveFreeBytes,
    backupsDrive,
  ];
}
