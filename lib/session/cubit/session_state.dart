part of 'session_cubit.dart';

/// Lifecycle of a session persistence action.
enum SessionStatus {
  /// No action in progress.
  idle,

  /// An action is running.
  working,

  /// The last action succeeded.
  success,

  /// The last action failed.
  failure,
}

/// Which session action succeeded, for localized UI messaging.
enum SessionOutcome {
  /// [SessionCubit.save] wrote the live rig back to the open session.
  saved,

  /// The live rig was saved under a new identity, which is now current: a
  /// [SessionCubit.saveAs], or a [SessionCubit.save] with no open session,
  /// which takes the next automatic name.
  savedAs,

  /// A [SessionCubit.open] succeeded.
  loaded,

  /// A [SessionCubit.newLoop] started an empty session under the next automatic
  /// name, which is now current.
  newLoop,

  /// A session was renamed.
  renamed,

  /// A session was deleted.
  deleted,

  /// A saved session was copied under a new name.
  duplicated,

  /// A session was moved to another folder.
  moved,

  /// A folder was created.
  folderCreated,

  /// A folder was renamed.
  folderRenamed,

  /// An empty folder was deleted.
  folderDeleted,

  /// A session was hidden from the Sessions face, or put back on it
  /// (#1921).
  faceListChanged,
}

/// What a [SessionOutcome.saved] did to the open session's audio when it
/// wrote a rig with none over a session that held some (SEG-110). A Save of
/// an empty rig is allowed: it keeps a session's settings to loop live on.
enum DroppedAudio {
  /// Clear all can still be undone: [SessionCubit.undoDroppedAudio] puts the
  /// takes back and saves them again.
  undoable,

  /// Nothing can bring the takes back: they were cleared another way, or a
  /// new take retired the restore point.
  gone,
}

/// The open session a save nobody asked for left as it was, because the live
/// rig held less audio than it does, and the new session the rig was saved
/// as instead, both by name (SEG-138).
typedef SavedApart = ({String session, String changes});

/// A classified failure kind, so the UI can show a localized, human-readable
/// message instead of a raw `toString()`.
enum SessionError {
  /// The session was written by a newer, incompatible version of the app.
  unsupportedVersion,

  /// The session was written by an older version of the app that this one
  /// cannot convert; the bundle was left untouched.
  unconvertible,

  /// A save-as / rename / duplicate targeted a name another session carries.
  nameCollision,

  /// A new folder or a folder's rename targeted a name that is taken.
  folderNameCollision,

  /// The session bundle's overdub-layer data is corrupt or foreign.
  corruptLayers,

  /// A track's length does not fit the session's looper mode (SEG-200): the
  /// session is refused as it is, not rewritten.
  modeMismatch,

  /// Recordings the session names are missing or damaged (SEG-58);
  /// [SessionState.audioToRepair] lists them.
  audioDamaged,

  /// Any other failure (I/O, engine, etc.); see [SessionState.errorMessage].
  unknown,

  /// A loaded rig is stopped until its full boot-settings image is recovered.
  bootPersistence,

  /// Refused at its commit because another operation it must not overlap is
  /// in flight; [SessionState.refusedBy] names it (the guard table, #1198).
  busy,

  /// Writing the live rig failed; the catalog and the open session are as
  /// they were (the 19/05 banner).
  saveFailed,

  /// The open session cannot be deleted (plan D6).
  currentSessionProtected,

  /// A folder that still holds sessions cannot be deleted.
  folderNotEmpty,

  /// An Open or New session ended a take in progress, and it did not finish in
  /// time; nothing was saved, opened or cleared.
  captureInProgress,

  /// A New session started and is current, but its empty bundle could not be
  /// written yet: the first Save writes it.
  newLoopNotSaved,

  /// The Undo on a Save that dropped the audio (SEG-110) did not bring
  /// every cleared take back: the engine refused it, or it did not land in
  /// time. The session was not saved again.
  audioNotRestored,

  /// A New session with a template (#1513) was refused because the template
  /// would go over the effects budget. The take in progress has ended and
  /// the outgoing session is saved; no new session started.
  templateDoesNotFit,

  /// A New session with a template was refused because an input it records
  /// has gone since it was chosen (SEG-280). As for [templateDoesNotFit], the
  /// outgoing session is saved and no new session started.
  templateInputsChanged,

  /// The loops of a session, from a computer that has more memory, do not fit
  /// in this device's (SEG-300). The open session plays on.
  notEnoughMemory,
}

/// State of the [SessionCubit].
///
/// Two logical parts: the **per-action result** ([status] plus [outcome] /
/// [error] / [errorMessage] for the last action) and the **durable catalog**
/// ([currentSessionId] and [currentSessionName] — the document model's open
/// session — and [sessions] — the picker list). The catalog fields survive
/// across action transitions; the result fields describe only the most recent
/// action. Neither is persisted to disk (the current session is a runtime
/// pointer).
class SessionState extends Equatable {
  /// Creates a [SessionState].
  const new({
    this.status = SessionStatus.idle,
    this.outcome,
    this.error,
    this.errorMessage,
    this.failedSessionId,
    this.audioToRepair = const [],
    this.takenName,
    this.currentSessionId,
    this.currentSessionName,
    this.sessions = const [],
    this.folders = const [],
    this.hiddenFromFace = const {},
    this.bootRecoveryRequired = false,
    this.conversion,
    this.refusedBy,
    this.failureCount = 0,
    this.trackNamesNotSaved = false,
    this.keptSessionName,
    this.savedApart,
    this.droppedAudio,
    this.unavailableInstruments = const [],
    this.unsavedChanges = false,
    this.edited = false,
  });

  /// The current action status.
  final SessionStatus status;

  /// Which action succeeded, for localized success messaging.
  final SessionOutcome? outcome;

  /// The classified failure kind, for localized error messaging.
  final SessionError? error;

  /// The raw failure message, for diagnostics / the unknown-error fallback.
  final String? errorMessage;

  /// The session a failed action addressed (an Open's target), or null when
  /// the failure concerns no one session. A per-action result, like [error].
  final SessionId? failedSessionId;

  /// For [SessionError.audioDamaged]: the recordings to find before the
  /// session can open. A per-transition result, like [error].
  final List<AudioToRepair> audioToRepair;

  /// For [SessionError.nameCollision] and [SessionError.folderNameCollision]:
  /// the name that is taken. A per-action result, like [error].
  final String? takenName;

  /// The bundle id of the session currently open (the document model), or
  /// `null` when none is loaded. A runtime pointer — never persisted. The id
  /// is the identity every catalog action addresses; a rename never changes
  /// it.
  final SessionId? currentSessionId;

  /// The display name of the open session, for the stage header, or `null`
  /// when none is loaded. Follows a rename of the open session.
  final String? currentSessionName;

  /// Whether the open session is on disk. A New session whose first save
  /// failed has a name but no saved version.
  bool get currentSessionSaved => sessions.any((s) => s.id == currentSessionId);

  /// The saved-session catalog, for the picker.
  final List<SessionSummary> sessions;

  /// The name a save with no open session takes, over [sessions]: what
  /// [SessionCubit.save] picks while the catalog is as last listed.
  String get nextAutomaticName => SessionRepository.automaticNameAfter(
    SessionCubit.automaticNamePrefix,
    sessions,
  );

  /// The catalog's one-level folders, sorted, for the Library's chips and
  /// Move to folder.
  final List<String> folders;

  /// The sessions the player keeps off the Sessions face (#1921). The face
  /// lists every other saved session.
  final Set<SessionId> hiddenFromFace;

  /// The new rig was accepted but boot settings or bindings still need Retry.
  final bool bootRecoveryRequired;

  /// What the player is told about a session that was just converted from
  /// an older version, or null. A per-transition result, like [outcome].
  final SessionConversionNotice? conversion;

  /// For [SessionError.busy]: the kind of operation that refused the action.
  /// Per-transition, like [error].
  final GuardKind? refusedBy;

  /// Whether a New session with a template started but could not write its
  /// track names (#1513). A per-transition result, like [conversion].
  final bool trackNamesNotSaved;

  /// The name the outgoing session was saved under by a New session that was
  /// asked to announce it (one asked by foot), or null: the Library's New
  /// session said so on its sheet, and an unchanged session was not saved. Set
  /// on the New session's outcome, and on [SessionError.newLoopNotSaved], where
  /// the new session started all the same. A per-transition result, like
  /// [conversion].
  final String? keptSessionName;

  /// The session a save nobody asked for (before an Open, a New session or a
  /// power-off) left as it was, and the one the live rig was saved as
  /// instead, or null when it did not. Set on the action's outcome, and on a
  /// failure after that save. A per-transition result, like [conversion].
  final SavedApart? savedApart;

  /// Whether a Save wrote a rig with no audio over a session that held
  /// some, and whether that can be undone, or null when it did not. A
  /// per-transition result, like [conversion].
  final DroppedAudio? droppedAudio;

  /// The instruments a just-opened session names whose sound this build
  /// lacks (#1197 D6): each one's slot is silent, with its definition and
  /// routes kept, and the rest of the session recalled. A per-transition
  /// result, like [conversion].
  final List<String> unavailableInstruments;

  /// Whether the live rig had changed since its last save or open, when
  /// [SessionCubit.checkUnsavedChanges] last looked. Durable, and as old as
  /// that look or the save or open since.
  final bool unsavedChanges;

  /// Whether the player has edited the rig since its last save or open, when
  /// [SessionCubit.followEdits] last looked: what the stage marks beside the
  /// session name. [unsavedChanges] asks the stricter question before a
  /// power-off and counts what cannot be compared as changed; this one says
  /// only what is known.
  final bool edited;

  /// How many actions have failed so far. Durable: a later emit that only
  /// re-lists the catalog keeps it, so a view can tell a failure it has
  /// already seen from a new one.
  final int failureCount;

  /// Returns a copy for the next emit.
  ///
  /// The **result** fields ([outcome] / [error] / [errorMessage] /
  /// [failedSessionId] / [audioToRepair] / [takenName] / [conversion] /
  /// [trackNamesNotSaved] /
  /// [keptSessionName] / [savedApart] / [droppedAudio] /
  /// [unavailableInstruments]) are
  /// per-transition: they default to `null` or false (cleared) unless passed,
  /// so a fresh status never carries a stale result. The **durable** fields
  /// ([currentSessionId] / [currentSessionName] / [sessions] / [folders] /
  /// [hiddenFromFace] / [unsavedChanges] / [edited]) are preserved unless overridden.
  SessionState copyWith({
    SessionStatus? status,
    SessionOutcome? outcome,
    SessionError? error,
    String? errorMessage,
    SessionId? failedSessionId,
    List<AudioToRepair> audioToRepair = const [],
    String? takenName,
    SessionId? currentSessionId,
    String? currentSessionName,
    List<SessionSummary>? sessions,
    List<String>? folders,
    Set<SessionId>? hiddenFromFace,
    bool? bootRecoveryRequired,
    SessionConversionNotice? conversion,
    GuardKind? refusedBy,
    int? failureCount,
    bool trackNamesNotSaved = false,
    String? keptSessionName,
    SavedApart? savedApart,
    DroppedAudio? droppedAudio,
    List<String> unavailableInstruments = const [],
    bool? unsavedChanges,
    bool? edited,
  }) => SessionState(
    status: status ?? this.status,
    outcome: outcome,
    error: error,
    errorMessage: errorMessage,
    failedSessionId: failedSessionId,
    audioToRepair: audioToRepair,
    takenName: takenName,
    currentSessionId: currentSessionId ?? this.currentSessionId,
    currentSessionName: currentSessionName ?? this.currentSessionName,
    sessions: sessions ?? this.sessions,
    folders: folders ?? this.folders,
    hiddenFromFace: hiddenFromFace ?? this.hiddenFromFace,
    bootRecoveryRequired: bootRecoveryRequired ?? this.bootRecoveryRequired,
    conversion: conversion,
    refusedBy: refusedBy,
    failureCount: failureCount ?? this.failureCount,
    trackNamesNotSaved: trackNamesNotSaved,
    keptSessionName: keptSessionName,
    savedApart: savedApart,
    droppedAudio: droppedAudio,
    unavailableInstruments: unavailableInstruments,
    unsavedChanges: unsavedChanges ?? this.unsavedChanges,
    edited: edited ?? this.edited,
  );

  @override
  List<Object?> get props => [
    status,
    outcome,
    error,
    errorMessage,
    failedSessionId,
    audioToRepair,
    takenName,
    currentSessionId,
    currentSessionName,
    sessions,
    folders,
    hiddenFromFace,
    bootRecoveryRequired,
    conversion,
    refusedBy,
    failureCount,
    trackNamesNotSaved,
    keptSessionName,
    savedApart,
    droppedAudio,
    unavailableInstruments,
    unsavedChanges,
    edited,
  ];
}

/// The notice for a session converted on open from an older version.
class SessionConversionNotice extends Equatable {
  /// Creates a [SessionConversionNotice].
  const new({
    required this.fromVersion,
    required this.written,
    this.changes = const {},
  });

  /// The schema the session was saved with.
  final int fromVersion;

  /// Whether the converted session was written back with the original kept
  /// beside it. When false the original file is unchanged on disk.
  final bool written;

  /// The audible changes the conversion made, each told to the player.
  final Set<SessionConversionChange> changes;

  @override
  List<Object?> get props => [fromVersion, written, changes];
}
