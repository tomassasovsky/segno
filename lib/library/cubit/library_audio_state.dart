part of 'library_audio_cubit.dart';

/// The Audio tab's lists (`LibAudio`'s chips).
enum LibraryAudioFolder {
  /// Finished recordings, the recovered ones included.
  performances,

  /// Each saved session's mixdown.
  sessions,

  /// Selected tracks saved as one file (#1202).
  saved,
}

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

/// What an `Export to USB` writes.
enum LibraryAudioExportKind {
  /// A recording's main output: one WAV, or its parts as consecutive files.
  recording,

  /// A recording's DAW package: its parts, rendered stems and the Live Set.
  dawPackage,

  /// A session's mixdown.
  mixdown,

  /// A session's stems, one per lane.
  stems,

  /// A saved file.
  savedAudio,
}

/// A copy to USB, of the item [key]: asked about, running, or over. It stays
/// with its item, so another one can be selected meanwhile.
sealed class LibraryAudioExport extends Equatable {
  const new(this.key);

  /// The item it copies ([LibraryAudioItem.key]).
  final String key;
}

/// Two or more drives can take it: which one is being asked.
final class LibraryExportChoosingDrive extends LibraryAudioExport {
  /// Creates the question for the item [key].
  const new(super.key);

  @override
  List<Object?> get props => [key];
}

/// What to copy is being asked (`LibAudioCopy`).
final class LibraryExportChoosing extends LibraryAudioExport {
  /// Creates the question for the item [key], going to [drive].
  const new(super.key, {required this.drive});

  /// The drive's label; empty when it has none.
  final String drive;

  @override
  List<Object?> get props => [key, drive];
}

/// Copying (`LibAudioCopying`), or rendering the stems of a DAW project.
final class LibraryExportRunning extends LibraryAudioExport {
  /// Creates the running copy of [name] to [drive]; with no [drive], the
  /// render of its stems for `Make DAW project`.
  const new(
    super.key, {
    required this.name,
    required this.drive,
    this.generation,
    this.fraction = 0,
    this.cancelling = false,
  });

  /// What is being copied.
  final String name;

  /// The drive's label, empty when it has none; null while the stems of a
  /// DAW project render, which go to no drive.
  final String? drive;

  /// Which drive it goes to ([RemovableVolume.generation]); null with no
  /// [drive].
  final int? generation;

  /// The share done: of a copy's bytes, or of the render.
  final double fraction;

  /// Whether `Cancel` is no longer offered: it was pressed and the job is
  /// stopping, or a DAW project's files are being written.
  final bool cancelling;

  @override
  List<Object?> get props => [
    key,
    name,
    drive,
    generation,
    fraction,
    cancelling,
  ];
}

/// The name is taken on the drive: `Keep both` or `Replace`.
final class LibraryExportConflict extends LibraryAudioExport {
  /// Creates the conflict for [name].
  const new(super.key, {required this.name});

  /// The copy's name.
  final String name;

  @override
  List<Object?> get props => [key, name];
}

/// No writable drive, or it went away.
final class LibraryExportNeedsDrive extends LibraryAudioExport {
  /// Creates the request for a drive.
  const new(super.key);

  @override
  List<Object?> get props => [key];
}

/// Done (`LibAudioCopied`).
final class LibraryExportDone extends LibraryAudioExport {
  /// Creates the done state of a copy into [folder] on [drive].
  const new(
    super.key, {
    required this.generation,
    required this.drive,
    required this.folder,
  });

  /// Which drive it is on ([RemovableVolume.generation]).
  final int generation;

  /// The drive's label; empty when it has none.
  final String drive;

  /// The folder it is in, as the drive names it.
  final String folder;

  @override
  List<Object?> get props => [key, generation, drive, folder];
}

/// It stopped with [error], and the drive is as it was.
final class LibraryExportFailed extends LibraryAudioExport {
  /// Creates the failure.
  const new(super.key, this.error);

  /// Why.
  final LibraryAudioError error;

  @override
  List<Object?> get props => [key, error];
}

/// Why an action on the selected item did not go through.
enum LibraryAudioError {
  /// The drive has too little room for the export.
  notEnoughSpace,

  /// The drive is mounted read-only.
  readOnly,

  /// A file of the export is larger than the drive's filesystem holds: a
  /// FAT32 drive holds no file of 4 GiB or more (#1794). Nothing was
  /// written.
  tooLargeForDrive,

  /// The export failed for another reason; the drive was left as it was.
  exportFailed,

  /// The DAW project could not be written into the recording.
  dawProjectFailed,

  /// A take is being recorded or rendered, or the console is shutting down.
  deleteBusy,

  /// The take's render is still writing its stems: the DAW project and the
  /// DAW package wait for it.
  stillRendering,

  /// Another operation forbids reading the take now (the guard table).
  exportBusy,

  /// The recording or saved file could not be deleted.
  deleteFailed,
}

/// Why a recording kept its name, for the sheet that asked for another.
enum LibraryRenameProblem {
  /// The name has nothing a file name can hold.
  invalid,

  /// Another recording has the name.
  taken,

  /// A take is being recorded or rendered, or something else holds this one.
  busy,

  /// The recording could not be renamed; it is as it was.
  failed,
}

/// Why the recording the Library was asked to show is not in its list.
sealed class LibraryUnlisted extends Equatable {
  const new();

  @override
  List<Object?> get props => const [];
}

/// It was recorded to a USB drive: the list holds the console's own
/// recordings.
final class LibraryRecordingOnDrive extends LibraryUnlisted {
  /// Creates the reason for a recording on [drive].
  const new(this.drive);

  /// The drive's label, empty when it has none; null when the drive is not
  /// connected.
  final String? drive;

  @override
  List<Object?> get props => [drive];
}

/// It was renamed or deleted.
final class LibraryRecordingGone extends LibraryUnlisted {
  /// Creates the reason.
  const new();
}

/// A file playing through Listen.
class LibraryAudioPreview extends Equatable {
  /// Creates the preview of the item [key].
  const new({
    required this.key,
    required this.frames,
    required this.sampleRate,
    this.position = 0,
    this.truncated = false,
    this.starting = false,
  });

  /// The item that plays.
  final String key;

  /// Its length as decoded, in frames.
  final int frames;

  /// The rate [frames] and [position] count at.
  final int sampleRate;

  /// Frames played.
  final int position;

  /// Whether only the first two minutes play.
  final bool truncated;

  /// Whether the file is still decoding; pressing again withdraws it.
  final bool starting;

  /// This preview at [position].
  LibraryAudioPreview at(int position) => LibraryAudioPreview(
    key: key,
    frames: frames,
    sampleRate: sampleRate,
    position: position,
    truncated: truncated,
  );

  @override
  List<Object?> get props => [
    key,
    frames,
    sampleRate,
    position,
    truncated,
    starting,
  ];
}

/// The Audio tab's state: the lists' items, which one shows, the
/// selection with its waveform, Listen, and the copy to USB.
class LibraryAudioState extends Equatable {
  /// Creates a [LibraryAudioState].
  const new({
    this.loaded = false,
    this.failedFolders = const {},
    this.folder = LibraryAudioFolder.performances,
    this.query = '',
    this.recordings = const [],
    this.mixdowns = const [],
    this.saved = const [],
    this.selectedKey,
    this.unlisted,
    this.peaks,
    this.preview,
    this.previewRefusal,
    this.export,
    this.error,
    this.dawProjectWritten = false,
    this.deleteBlockedBy,
    this.renameProblem,
  });

  /// Whether the lists have been read once.
  final bool loaded;

  /// The lists whose last read failed; they are empty then.
  final Set<LibraryAudioFolder> failedFolders;

  /// The list that shows.
  final LibraryAudioFolder folder;

  /// The search text; empty lists every item.
  final String query;

  /// Finished recordings, newest first.
  final List<LibraryRecording> recordings;

  /// Saved sessions that have a mixdown, in catalog order.
  final List<LibraryMixdown> mixdowns;

  /// Saved files, newest first.
  final List<LibrarySavedAudio> saved;

  /// The selected item's key.
  final String? selectedKey;

  /// Why the recording the Library was asked to show is not in the list, or
  /// null. A selection clears it.
  final LibraryUnlisted? unlisted;

  /// The selected item's waveform, once read; null while reading or when it
  /// does not read.
  final List<double>? peaks;

  /// What Listen plays, or null.
  final LibraryAudioPreview? preview;

  /// Why the last Listen did not start.
  final LibraryListenRefusal? previewRefusal;

  /// The copy to USB, or null.
  final LibraryAudioExport? export;

  /// Why the last DAW project or Delete failed, or null.
  final LibraryAudioError? error;

  /// Whether `DAW project` just wrote the project into the recording.
  final bool dawProjectWritten;

  /// The purpose of the operation that holds the selected recording (its
  /// export), while Delete would be refused; null when Delete may go.
  final String? deleteBlockedBy;

  /// Why the last rename did not go through; null when it did.
  final LibraryRenameProblem? renameProblem;

  /// Whether the last read of the list that shows failed.
  bool get loadFailed => failedFolders.contains(folder);

  /// The list's items that match the search.
  List<LibraryAudioItem> get items {
    final needle = query.trim().toLowerCase();
    final all = switch (folder) {
      LibraryAudioFolder.performances => recordings,
      LibraryAudioFolder.sessions => mixdowns,
      LibraryAudioFolder.saved => saved,
    };
    return [
      for (final item in all)
        if (needle.isEmpty || item.name.toLowerCase().contains(needle)) item,
    ];
  }

  /// The selected item, while the list shows it.
  LibraryAudioItem? get selected =>
      items.where((i) => i.key == selectedKey).firstOrNull;

  /// The selected item's copy to USB, or null when it has none.
  LibraryAudioExport? get selectedExport =>
      export?.key == selectedKey ? export : null;

  /// The copy that runs for an item other than the selected one, which has
  /// to end before the selected one can be copied; or null.
  LibraryExportRunning? get otherRunning => switch (export) {
    final LibraryExportRunning running when running.key != selectedKey =>
      running,
    _ => null,
  };

  /// Returns a copy for the next emit.
  LibraryAudioState copyWith({
    bool? loaded,
    Set<LibraryAudioFolder>? failedFolders,
    LibraryAudioFolder? folder,
    String? query,
    List<LibraryRecording>? recordings,
    List<LibraryMixdown>? mixdowns,
    List<LibrarySavedAudio>? saved,
    String? selectedKey,
    LibraryUnlisted? unlisted,
    List<double>? peaks,
    LibraryAudioPreview? preview,
    LibraryListenRefusal? previewRefusal,
    LibraryAudioExport? export,
    LibraryAudioError? error,
    bool? dawProjectWritten,
    String? deleteBlockedBy,
    LibraryRenameProblem? renameProblem,
    bool clearRenameProblem = false,
    bool clearDeleteBlockedBy = false,
    bool clearSelection = false,
    bool clearPeaks = false,
    bool clearPreview = false,
    bool clearRefusal = false,
    bool clearExport = false,
    bool clearError = false,
  }) => LibraryAudioState(
    loaded: loaded ?? this.loaded,
    failedFolders: failedFolders ?? this.failedFolders,
    folder: folder ?? this.folder,
    query: query ?? this.query,
    recordings: recordings ?? this.recordings,
    mixdowns: mixdowns ?? this.mixdowns,
    saved: saved ?? this.saved,
    selectedKey: clearSelection ? null : (selectedKey ?? this.selectedKey),
    unlisted: clearSelection || selectedKey != null
        ? unlisted
        : (unlisted ?? this.unlisted),
    peaks: clearPeaks || clearSelection ? null : (peaks ?? this.peaks),
    preview: clearPreview ? null : (preview ?? this.preview),
    previewRefusal: clearRefusal
        ? null
        : (previewRefusal ?? this.previewRefusal),
    export: clearExport ? null : (export ?? this.export),
    error: clearError ? null : (error ?? this.error),
    dawProjectWritten: dawProjectWritten ?? this.dawProjectWritten,
    deleteBlockedBy: clearDeleteBlockedBy
        ? null
        : (deleteBlockedBy ?? this.deleteBlockedBy),
    renameProblem: clearRenameProblem
        ? null
        : (renameProblem ?? this.renameProblem),
  );

  @override
  List<Object?> get props => [
    loaded,
    failedFolders,
    folder,
    query,
    recordings,
    mixdowns,
    saved,
    selectedKey,
    unlisted,
    peaks,
    preview,
    previewRefusal,
    export,
    error,
    dawProjectWritten,
    deleteBlockedBy,
    renameProblem,
  ];
}
