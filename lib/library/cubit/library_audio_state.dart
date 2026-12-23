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

/// What to copy is being asked (`LibAudioCopy`).
final class LibraryExportChoosing extends LibraryAudioExport {
  /// Creates the question for the item [key], going to [drive].
  const new(super.key, {required this.drive});

  /// The drive's label; empty when it has none.
  final String drive;

  @override
  List<Object?> get props => [key, drive];
}

/// Copying (`LibAudioCopying`).
final class LibraryExportRunning extends LibraryAudioExport {
  /// Creates the running copy of [name] to [drive].
  const new(
    super.key, {
    required this.name,
    required this.drive,
    this.fraction = 0,
    this.cancelling = false,
  });

  /// What is being copied.
  final String name;

  /// The drive's label; empty when it has none.
  final String drive;

  /// The share of its bytes copied.
  final double fraction;

  /// Whether `Cancel` was pressed and the copy is stopping.
  final bool cancelling;

  @override
  List<Object?> get props => [key, name, drive, fraction, cancelling];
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
  const new(super.key, {required this.drive, required this.folder});

  /// The drive's label; empty when it has none.
  final String drive;

  /// The folder it is in, as the drive names it.
  final String folder;

  @override
  List<Object?> get props => [key, drive, folder];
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
    this.folder = LibraryAudioFolder.performances,
    this.query = '',
    this.recordings = const [],
    this.mixdowns = const [],
    this.saved = const [],
    this.selectedKey,
    this.peaks,
    this.preview,
    this.previewRefusal,
    this.export,
    this.error,
    this.dawProjectWritten = false,
    this.deleteBlockedBy,
  });

  /// Whether the lists have been read once.
  final bool loaded;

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
    LibraryAudioFolder? folder,
    String? query,
    List<LibraryRecording>? recordings,
    List<LibraryMixdown>? mixdowns,
    List<LibrarySavedAudio>? saved,
    String? selectedKey,
    List<double>? peaks,
    LibraryAudioPreview? preview,
    LibraryListenRefusal? previewRefusal,
    LibraryAudioExport? export,
    LibraryAudioError? error,
    bool? dawProjectWritten,
    String? deleteBlockedBy,
    bool clearDeleteBlockedBy = false,
    bool clearSelection = false,
    bool clearPeaks = false,
    bool clearPreview = false,
    bool clearRefusal = false,
    bool clearExport = false,
    bool clearError = false,
  }) => LibraryAudioState(
    loaded: loaded ?? this.loaded,
    folder: folder ?? this.folder,
    query: query ?? this.query,
    recordings: recordings ?? this.recordings,
    mixdowns: mixdowns ?? this.mixdowns,
    saved: saved ?? this.saved,
    selectedKey: clearSelection ? null : (selectedKey ?? this.selectedKey),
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
  );

  @override
  List<Object?> get props => [
    loaded,
    folder,
    query,
    recordings,
    mixdowns,
    saved,
    selectedKey,
    peaks,
    preview,
    previewRefusal,
    export,
    error,
    dawProjectWritten,
    deleteBlockedBy,
  ];
}
