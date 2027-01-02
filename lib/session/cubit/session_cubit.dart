import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:clock/clock.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/instruments/application/instrument_settings.dart'
    show InstrumentsRecoveryException;
import 'package:segno/logging/log_sink.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/new_loop_template.dart';
import 'package:segno/session/session_mapping.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

part 'session_state.dart';

/// A rig's fingerprints: of `all` that a save would write
/// ([SessionRepository.fingerprint]) and of the player's `edits` in it
/// ([SessionRepository.editsFingerprint]). Its `routes` are the tracks' inputs
/// and outputs. Its `setup` is the input pans and output settings, null when
/// the live ones are not the open interface's: then they are not compared. Its
/// `monitors` are how each input is heard, apart because the pairs of an
/// interface that opens change them.
typedef _RigFingerprint = ({
  String all,
  String edits,
  MixSettingsSnapshot routes,
  Map<int, InputMonitor> monitors,
  _Setup? setup,
});
typedef _Setup = ({InputSetup pans, SessionOutputSetup outputs});

/// An input missing from one of them is not heard, as the default monitor.
bool _sameMonitors(Map<int, InputMonitor> a, Map<int, InputMonitor> b) =>
    {...a.keys, ...b.keys}.every(
      (input) =>
          (a[input] ?? InputMonitor(input: input)) ==
          (b[input] ?? InputMonitor(input: input)),
    );

bool _sameRig(_RigFingerprint a, _RigFingerprint b) =>
    a.all == b.all && _sameSetup(a, b);

bool _sameEdits(_RigFingerprint a, _RigFingerprint b) =>
    a.edits == b.edits && _sameSetup(a, b);

bool _sameSetup(_RigFingerprint a, _RigFingerprint b) =>
    a.routes == b.routes &&
    _sameMonitors(a.monitors, b.monitors) &&
    (a.setup == null || b.setup == null || a.setup == b.setup);

MixSettingsSnapshot _routesOf(MixSettingsSnapshot mix) => MixSettingsSnapshot(
  laneInputs: mix.laneInputs,
  laneOutputs: mix.laneOutputs,
  laneCounts: mix.laneCounts,
);

/// Drives session persistence (save / open) and the session catalog (list /
/// save-as / rename / duplicate / delete), tracking the open session by its
/// bundle id so a plain [save] writes back without re-prompting (the document
/// model).
///
/// Composes three repositories at the bloc level (repositories never import
/// repositories): the session repository does the file I/O + owns the catalog
/// layout, the looper repository — the single owner of looper state — applies a
/// loaded session to the engine and supplies the live chains a save captures,
/// and the performance repository is disarmed+finalized before a load applies
/// (a session load while armed would otherwise pull the rug out from under an
/// in-progress capture).
class SessionCubit({
  required final SessionRepository _repository,
  required final LooperRepository _looper,
  required final PerformanceRepository _performance,
  required final MixSettingsCoordinator _mixSettings,
  required final FxChainPersistence _fxPersistence,
  required final SettingsRepository _settings,
  required final MixSettingsPersistence _mixPersistence,
  required final SessionSettingsCoordinator _captureSettings,
  required final LogSink _log,

  /// The app's one guard table (accepted behaviour 6.12). Applying a session
  /// holds a `sessionApply` guard from its commit to the end of its boot, so
  /// a take, a device change or a calibration cannot start under it, and it
  /// is refused while one of those (or a shutdown) is in flight.
  required final GuardRegistry _guards,
  required final SessionControls _controls,

  /// How long an Open or New session waits for a take it ended to finish: the
  /// take ends at its Record timing, which can be the next bar or loop top.
  final Duration _captureEndTimeout = const Duration(seconds: 20),
}) extends Cubit<SessionState> {
  /// Creates a [SessionCubit] backed by [_repository], [_looper], and
  /// [_performance].
  ///
  /// Through [_controls] this cubit releases any held momentary BEFORE a
  /// load applies its rig, tells the controls AFTER it that a session was
  /// loaded (see [open] for why the two halves sit on opposite sides of the
  /// apply), and follows the session commands a control can be assigned. It
  /// is shared through the session repository rather than a `ControlCubit`
  /// dependency for the usual reason: a cubit never calls a cubit. A load
  /// signal and a release are direct calls into the controls: they have
  /// settled a load before this cubit says it loaded, and a throw there
  /// reaches this cubit, which rolls back or fails the boot on it. The
  /// commands arrive as a synchronous stream, each run on its own. A session
  /// carries no pedal map: the console's is the only one (SEG-197).
  this : super(const SessionState()) {
    _commandSub = _controls.commands.listen(
      (command) => unawaited(switch (command) {
        NewSessionCommand() => newLoop(announceKept: true),
        SaveSessionCommand() => save(),
        OpenSessionCommand(:final id) => open(id),
        OpenSongCommand(:final id, :final setlist, :final savedLoops) =>
          openSong(id, setlist: setlist, savedLoops: savedLoops),
        RefreshSessionsCommand() => refreshSessions(),
      }),
    );
    _mixSettings
      ..onInterfaceLoaded = _followInterface
      ..onPairsFollowed = _followPairs;
  }

  /// Has the saved routes follow the console's pairs as the live ones do, so
  /// that linking a pair is no edit of the session.
  void _followPairs(List<int> tracks, InputSetup inputs) {
    final saved = _savedFingerprint;
    if (saved == null) return;
    _savedFingerprint = (
      all: saved.all,
      edits: saved.edits,
      routes: _routesOf(
        saved.routes.copyWith(inputSetup: inputs).withWholePairs(tracks),
      ),
      monitors: saved.monitors,
      setup: saved.setup,
    );
  }

  /// Takes the setup loaded for another audio interface as saved, unless the
  /// player had changed the one it replaced, [left]: a change of interface is
  /// no edit of the session.
  void _followInterface(MixSettingsSnapshot? left) {
    final saved = _savedFingerprint;
    if (saved == null) return;
    final setup = saved.setup;
    final changed =
        setup != null &&
        (left == null ||
            setup !=
                (
                  pans: InputSetup(pan: left.inputSetup.pan),
                  outputs: sessionOutputSetup(left.outputSetup),
                ));
    final loaded = _mixSettings.durableSnapshot;
    _savedFingerprint = (
      all: saved.all,
      edits: saved.edits,
      routes: saved.routes,
      // The pairs it brings change how their right inputs are heard.
      monitors: monitorsInPairs(saved.monitors, loaded.inputSetup.pairs.keys),
      setup: changed
          ? setup
          : (
              // An instrument's pan does not come with an interface.
              pans: InputSetup(
                pan: loaded.inputSetup.pan,
              ).withInstrumentPansOf(setup?.pans ?? const InputSetup.empty()),
              outputs: sessionOutputSetup(loaded.outputSetup),
            ),
    );
  }

  // The session commands the controls send.
  late final StreamSubscription<SessionCommand> _commandSub;

  /// The song of a setlist the rig was opened as (SEG-309), as long as
  /// [_openedSong] gives it.
  _Song? _song;

  /// [_song] while it is the open session: a rig saved under another name,
  /// or another session opened, is no song of the set.
  _Song? get _openedSong => _song?.id == state.currentSessionId ? _song : null;

  /// What a refusal names a session apply by.
  static const String applyPurpose = 'opening a session';
  SessionId? _pendingLoadedId;
  String? _pendingLoadedName;
  List<SessionSummary>? _pendingLoadedSessions;
  FadeDurations? _pendingLoadedFade;
  bool _pendingLoadedNames = false;
  ({SessionBacking backing, double clickPan})? _pendingLoadedBacking;
  SessionConversionNotice? _pendingConversion;
  List<String> _pendingUnavailable = const [];
  _Outgoing? _pendingOutgoing;
  final _activeOperations = <Future<void>>{};
  Future<void>? _closingFuture;
  bool _closing = false;

  // ---- the session catalog (the document model) ----

  /// Reloads the saved-session catalog and its folders into state (for the
  /// Library). A quiet update — no working/success cycle.
  Future<void> refreshSessions() async {
    if (_closing || isClosed) return;
    final operation = _refreshSessions();
    _track(operation);
    await operation;
  }

  Future<void> _refreshSessions() async {
    final sessions = await _repository.listSessions();
    final folders = await _listFolders();
    final hiddenFromFace = await _readHiddenFromFace();
    if (_closing || isClosed) return;
    // A quiet re-list: the last action's result stays as it was.
    emit(
      state.copyWith(
        sessions: sessions,
        folders: folders,
        hiddenFromFace: hiddenFromFace,
        outcome: state.outcome,
        error: state.error,
        errorMessage: state.errorMessage,
        failedSessionId: state.failedSessionId,
        takenName: state.takenName,
        conversion: state.conversion,
        refusedBy: state.refusedBy,
      ),
    );
  }

  /// The catalog's folders, or the ones already in state when they cannot be
  /// read: an unreadable folder list must not fail the action that re-lists.
  Future<List<String>> _listFolders() async {
    try {
      return await _repository.listFolders();
    } on Object {
      return state.folders;
    }
  }

  /// The sessions kept off the Sessions face, or the ones already in state
  /// when they cannot be read: an unreadable file must not fail the action
  /// that re-lists.
  Future<Set<SessionId>> _readHiddenFromFace() async {
    try {
      return await _repository.readHiddenFromFace();
    } on Object {
      return state.hiddenFromFace;
    }
  }

  /// The name a save with no identity takes: `New session N`, the smallest N no
  /// catalog name carries (plan D4). A name is the session's data, not UI
  /// copy, so it is the same in every language.
  static const String automaticNamePrefix = 'New session';

  /// Saves the live rig as a NEW session under a fresh id, named [name], and
  /// makes it current. Rejects a name another session carries exactly
  /// (case-sensitively, as the appliance always has) with
  /// [SessionError.nameCollision] and writes nothing.
  Future<void> saveAs(String name) => _saveNew(name);

  /// Writes the live rig back to the open session with no prompt. With no
  /// open session it saves under the next automatic name ([automaticNamePrefix]
  /// `N`) and makes that current; naming stays optional (plan D4).
  ///
  /// A song that opened with empty tracks, whose session holds loops, is saved
  /// apart as [openSong] says, and its session keeps them.
  Future<void> save() {
    if (_closing || isClosed) return Future<void>.value();
    final id = state.currentSessionId;
    final name = state.currentSessionName;
    if (id == null) return _saveNew(null);
    final revision = _looper.sessionRevision;
    final generation = _looper.mixGeneration;
    final device = _looper.state.status.deviceName;
    final outgoing = _Outgoing();
    return _run(
      outgoing: outgoing,
      () => _captureSettings.runExclusive(() async {
        final heldAudio = await _holdsAudio(id);
        // The rig of a song that opened with empty tracks never held the
        // loops its session does, so a Save cannot take them away.
        if (heldAudio && (_openedSong?.empty ?? false)) {
          final written = await _saveSongApart(revision, generation, device);
          outgoing.apart = (session: name ?? id, changes: written.slug);
          return _ActionResult(
            SessionOutcome.savedAs,
            currentId: written.id,
            currentName: written.slug,
            sessions: written.sessions,
          );
        }
        final saved = await _asSaveFailure(
          () async => await _saveCurrentRig(
            await _repository.bundlePathOf(id),
            name,
            revision,
            generation,
            device,
          ),
        );
        _savedFingerprint = saved.fingerprint;
        // The song's session now holds what the rig does, so the next Save
        // takes nothing away from it.
        if (_openedSong case final song?) _song = song.saved();
        // A rig with no audio written over a session that held some (SEG-110)
        // is allowed: a session's settings saved to loop live on. The save
        // says so, and offers Undo while Clear all can still be undone.
        final DroppedAudio? dropped;
        if (!heldAudio || saved.hasAudio) {
          dropped = null;
        } else if (_looper.state.clearAllUndoable) {
          dropped = DroppedAudio.undoable;
        } else {
          dropped = DroppedAudio.gone;
        }
        _droppedAudioOf = dropped == DroppedAudio.undoable ? id : null;
        // Re-list, like every other mutation: the Library stays open, and its
        // date column reads the catalog — without this a just-saved session
        // goes on saying "yesterday".
        return _ActionResult(
          SessionOutcome.saved,
          sessions: await _repository.listSessions(),
          droppedAudio: dropped,
        );
      }),
    );
  }

  /// Saves for something that asks the player nothing about it, a restart, a
  /// shutdown or a backup (SEG-138): as [save], except that a rig that no
  /// longer holds all the audio of the open session's bundle is saved under
  /// the next automatic name instead, and the bundle stays as it was. The
  /// outcome is then [SessionOutcome.savedAs], with
  /// [SessionState.savedApart]. The loops of a song of a set are saved apart
  /// as [openSong] says.
  Future<void> saveKeepingAudio() {
    if (_closing || isClosed) return Future<void>.value();
    final id = state.currentSessionId;
    final name = state.currentSessionName;
    if (id == null) return _saveNew(null);
    final revision = _looper.sessionRevision;
    final generation = _looper.mixGeneration;
    final device = _looper.state.status.deviceName;
    final outgoing = _Outgoing();
    return _run(
      outgoing: outgoing,
      () => _captureSettings.runExclusive(() async {
        if (_openedSong != null) {
          final apart = await _preserveSong(revision, generation, device);
          if (apart != null) {
            outgoing.apart = (session: name ?? id, changes: apart);
          }
          return _ActionResult(
            apart == null ? SessionOutcome.saved : SessionOutcome.savedAs,
            sessions: await _repository.listSessions(),
          );
        }
        if (await _saveOpenKeepingAudio(
          id,
          name,
          revision,
          generation,
          device,
        )) {
          return _ActionResult(
            SessionOutcome.saved,
            sessions: await _repository.listSessions(),
          );
        }
        final written = await _writeNew(
          null,
          revision: revision,
          generation: generation,
          device: device,
        );
        outgoing.apart = (session: name ?? id, changes: written.slug);
        return _ActionResult(
          SessionOutcome.savedAs,
          currentId: written.id,
          currentName: written.slug,
          sessions: written.sessions,
        );
      }),
    );
  }

  /// The session whose audio the last Save dropped while Clear all could
  /// still be undone, or null. [undoDroppedAudio] gives it back.
  SessionId? _droppedAudioOf;

  /// How long [undoDroppedAudio] waits for the engine to put the cleared
  /// takes back before it gives up without saving.
  static const Duration _restoreTimeout = Duration(seconds: 2);

  /// Whether the saved bundle [id] holds recorded audio, per its manifest.
  /// A manifest that cannot be read counts as none: the save goes on as it
  /// always has, and its notice says nothing was dropped.
  Future<bool> _holdsAudio(SessionId id) async {
    try {
      return (await _repository.readPreview(id)).summary.trackCount > 0;
    } on Object {
      return false;
    }
  }

  /// The Undo on a Save that dropped the open session's audio
  /// ([DroppedAudio.undoable]): restores the takes Clear all cleared, through
  /// the same whole-rig undo the pedal and `⌘⇧C` run, then saves the session
  /// again with them, so the bundle is what it was before the Clear all.
  ///
  /// Does nothing when the takes cannot come back: another session was
  /// opened or saved since, or a new take retired the restore point. When
  /// the engine refuses the undo, or has not put every cleared track back
  /// within a moment, nothing is saved and the action fails with
  /// [SessionError.audioNotRestored], so the player is told.
  Future<void> undoDroppedAudio() async {
    final id = _droppedAudioOf;
    if (_closing || isClosed || id == null) return;
    if (id != state.currentSessionId || !_looper.state.clearAllUndoable) {
      _droppedAudioOf = null;
      return;
    }
    final cleared = {
      for (final track in _looper.state.tracks)
        if (track.clearRestore) track.channel,
    };
    if (!_looper.undoClearAll().isOk) {
      _failRestore();
      return;
    }
    _droppedAudioOf = null;
    final restoring = _awaitRestored(cleared);
    _track(restoring);
    final restored = await restoring;
    if (_closing || isClosed) return;
    if (!restored) {
      _failRestore();
      return;
    }
    if (id != state.currentSessionId) return;
    await save();
  }

  void _failRestore() => emit(
    state.copyWith(
      status: SessionStatus.failure,
      failureCount: state.failureCount + 1,
      error: SessionError.audioNotRestored,
      errorMessage: 'the cleared takes did not come back',
    ),
  );

  /// Waits until every track in [cleared] holds audio again, or
  /// [_restoreTimeout] passes. Every one, not the first: a save between two
  /// tracks' restores would write the rig half back.
  Future<bool> _awaitRestored(Set<int> cleared) async {
    bool back() => cleared.every(
      (channel) =>
          channel < _looper.state.tracks.length &&
          _looper.state.tracks[channel].hasContent,
    );
    final waited = Stopwatch()..start();
    while (!back()) {
      if (_closing || isClosed || waited.elapsed > _restoreTimeout) {
        return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    return true;
  }

  /// Saves the live rig under a fresh id, named [name] or, when null, the
  /// next automatic name, and makes it current.
  Future<void> _saveNew(String? name) {
    final revision = _looper.sessionRevision;
    final generation = _looper.mixGeneration;
    final device = _looper.state.status.deviceName;
    return _run(
      () => _captureSettings.runExclusive(() async {
        final (:id, :slug, :sessions) = await _writeNew(
          name,
          revision: revision,
          generation: generation,
          device: device,
        );
        return _ActionResult(
          SessionOutcome.savedAs,
          currentId: id,
          currentName: slug,
          sessions: sessions,
        );
      }),
    );
  }

  /// Writes the live rig under a fresh id, named [name] or the next
  /// automatic name, lists the catalog with it, and records its
  /// fingerprint. A failure at any step leaves no bundle behind. Runs inside
  /// `runExclusive`.
  Future<({SessionId id, String slug, List<SessionSummary> sessions})>
  _writeNew(
    String? name, {
    required int revision,
    required int generation,
    required String device,
  }) async {
    final String slug;
    if (name == null) {
      slug = await _repository.nextAutomaticName(automaticNamePrefix);
    } else {
      slug = _slugOf(name);
      if ((await _repository.listSessions()).any((s) => s.name == slug)) {
        throw SessionNameCollision(slug: slug);
      }
    }
    final id = await _repository.newSessionId();
    try {
      final (:fingerprint, hasAudio: _) = await _asSaveFailure(
        () async => await _saveCurrentRig(
          await _repository.bundlePathOf(id),
          slug,
          revision,
          generation,
          device,
          setupOf: state.currentSessionId,
        ),
      );
      final sessions = await _repository.listSessions();
      _savedFingerprint = fingerprint;
      return (id: id, slug: slug, sessions: sessions);
    } on Object {
      // Everything in the reserved directory is this save's own, as a
      // Duplicate's copy is: give it back with whatever the save wrote, so a
      // failed save leaves neither an empty reservation (which would list as
      // a folder) nor a bundle holding the name, which a Retry under that
      // name would collide with (SEG-106). The live rig still holds it all.
      await _repository.releaseSessionId(id);
      rethrow;
    }
  }

  /// The fingerprints of the rig as of its last save, open or boot baseline,
  /// or null when they are unknown. A live rig the same as it ([_sameRig])
  /// means there is nothing to preserve (plan D7).
  _RigFingerprint? _savedFingerprint;

  /// Records the rig's fingerprint as the boot baseline, so an Open of
  /// another session does not save a rig nobody has touched. Quiet: no
  /// working/success cycle. Does nothing once a fingerprint is known. A
  /// capture that fails leaves none; Open then preserves the rig only when it
  /// holds recorded audio.
  Future<void> recordBaseline() async {
    if (_closing || isClosed) return;
    if (_savedFingerprint != null) return;
    final operation = _captureSettings.runExclusive(() async {
      if (_savedFingerprint != null) return;
      _savedFingerprint = await _liveFingerprint();
    });
    _track(operation);
    try {
      await operation;
    } on Object {
      // No baseline: the next Open preserves the rig.
    }
  }

  /// The live rig's fingerprint, from the same capture a save runs first.
  /// Runs inside `runExclusive`.
  Future<_RigFingerprint> _liveFingerprint() async {
    final revision = _looper.sessionRevision;
    final generation = _looper.mixGeneration;
    final device = _looper.state.status.deviceName;
    bool stillOwned() =>
        !isClosed &&
        revision == _looper.sessionRevision &&
        generation == _looper.mixGeneration &&
        device == _looper.state.status.deviceName;
    final captured = await _captureSettings.capture(stillOwned: stillOwned);
    return _fingerprintOf(captured.settings, captured.chains);
  }

  /// Both fingerprints of one capture, so neither holds an edit that the
  /// other does not.
  _RigFingerprint _fingerprintOf(
    SessionSettings settings,
    SessionChains chains,
  ) => (
    all: _repository.fingerprint(settings: settings, chains: chains),
    edits: _repository.editsFingerprint(
      settings: settings,
      chains: chains,
      stopMuted: _looper.stopMutedLanes,
    ),
    routes: MixSettingsSnapshot(
      laneInputs: settings.laneInputs,
      laneOutputs: settings.laneOutputs,
      laneCounts: settings.laneCounts,
    ),
    monitors: monitorsFromSession(chains.monitors),
    setup: settings.interfaceKnown
        ? (
            pans: InputSetup(pan: settings.inputPans),
            outputs: settings.outputSetup,
          )
        : null,
  );

  /// Whether the live rig has changed since its last save, open or the boot
  /// baseline (plan D7). Null when the two cannot be compared: no baseline was
  /// taken, or the live rig's capture cannot run, as while a setting awaits
  /// recovery. Runs inside `runExclusive`.
  Future<bool?> _changedSinceSaved() async {
    final known = _savedFingerprint;
    if (known == null) return null;
    try {
      return !_sameRig(await _liveFingerprint(), known);
    } on Object {
      return null;
    }
  }

  /// Reads [SessionState.unsavedChanges] again. Writes nothing, holds no
  /// setting back, and is quiet: the last action's result stays as it was. A
  /// rig that cannot be compared, as during another action or while a mix edit
  /// is not settled, counts as changed, so work that may be unsaved is never
  /// called saved.
  void checkUnsavedChanges() {
    if (_closing || isClosed) return;
    final saved = _savedFingerprint;
    final live = _fingerprintNow();
    _emitQuietly(
      unsavedChanges: saved == null || live == null || !_sameRig(live, saved),
    );
  }

  /// Reads [SessionState.edited] again, for the mark beside the session name,
  /// which asks again and again. Writes nothing and is quiet, as
  /// [checkUnsavedChanges]; it differs from it in two ways:
  ///
  /// - A rig that cannot be compared yet, as during another action or while a
  ///   mix edit settles, keeps the last answer: the next look will tell. With
  ///   audio stopped the rig reads its tempo and loop from the settings and
  ///   not from the engine, so it is not compared either. With no saved
  ///   fingerprint to compare with, as after an Open that could not take one,
  ///   the session is marked until a save: a fingerprint taken later could
  ///   already hold edits.
  /// - A save writes more than the player edits: Stop in Record mutes the
  ///   track it stops (SEG-125), and the input trims and pairs are the
  ///   console's (SEG-204). Neither marks the session.
  void followEdits() {
    if (_closing || isClosed || state.status == SessionStatus.working) return;
    final saved = _savedFingerprint;
    final bool edited;
    if (saved == null) {
      edited = true;
    } else {
      if (!_looper.state.status.isConnected) return;
      final live = _fingerprintNow();
      if (live == null) return;
      // Equal in all a save writes, there is nothing to save either way.
      edited = !_sameEdits(live, saved) && !_sameRig(live, saved);
    }
    if (edited != state.edited) _emitQuietly(edited: edited);
  }

  /// The live rig's fingerprints read at once, or null when it cannot be
  /// compared now.
  _RigFingerprint? _fingerprintNow() {
    if (state.status == SessionStatus.working || !_captureSettings.mixSettled) {
      return null;
    }
    try {
      final (:chains, :settings) = _captureSettings.peek();
      return _fingerprintOf(settings, chains);
    } on Object {
      return null;
    }
  }

  /// Emits a new look at the rig; the last action's result stays as it was.
  void _emitQuietly({bool? unsavedChanges, bool? edited}) {
    emit(
      state.copyWith(
        unsavedChanges: unsavedChanges,
        edited: edited,
        outcome: state.outcome,
        error: state.error,
        errorMessage: state.errorMessage,
        failedSessionId: state.failedSessionId,
        audioToRepair: state.audioToRepair,
        takenName: state.takenName,
        conversion: state.conversion,
        refusedBy: state.refusedBy,
        trackNamesNotSaved: state.trackNamesNotSaved,
        keptSessionName: state.keptSessionName,
        savedApart: state.savedApart,
        droppedAudio: state.droppedAudio,
        unavailableInstruments: state.unavailableInstruments,
      ),
    );
  }

  /// Saves the outgoing rig before an Open replaces it, when it has changed
  /// since its last save, open or the boot baseline (plan D7): to its
  /// identity, or under the next automatic name, which then becomes current
  /// so a refused target leaves the saved rig named. Any failure is a
  /// [SessionError.saveFailed] and stops the Open before anything else
  /// changes.
  ///
  /// When the two cannot be compared, the rig is saved when it holds recorded
  /// audio, the part nothing else can bring back, and is otherwise left as it
  /// is: an Open that resolves a recovery notice stays possible, and an
  /// untouched rig is not saved. Runs inside `runExclusive`.
  ///
  /// The save never takes audio away from the open session (SEG-138): a rig
  /// that no longer holds all its bundle does is saved under the next automatic
  /// name instead, which then becomes current, and the bundle stays as it
  /// was; [outgoing] then names both.
  ///
  /// A song of a set is kept as [_preserveSong] says.
  ///
  /// Returns the name of the session that was kept, or null when nothing was
  /// saved.
  Future<String?> _preserveOutgoing(_Outgoing outgoing) async {
    final revision = _looper.sessionRevision;
    final generation = _looper.mixGeneration;
    final device = _looper.state.status.deviceName;
    if (_openedSong != null) {
      return await _preserveSong(revision, generation, device);
    }
    final changed =
        await _changedSinceSaved() ??
        _looper.state.tracks.any((t) => t.hasContent);
    if (!changed) return null;
    final id = state.currentSessionId;
    if (id != null) {
      final name = state.currentSessionName;
      // A bundle saved before names were metadata is named by its id, as
      // the catalog shows it.
      final stored = name ?? id;
      if (await _saveOpenKeepingAudio(id, name, revision, generation, device)) {
        return stored;
      }
      final changes = await _preserveAsNew(revision, generation, device);
      outgoing.apart = (session: stored, changes: changes);
      return stored;
    }
    return await _preserveAsNew(revision, generation, device);
  }

  /// Saves the live rig to the open session [id], unless that would take
  /// recorded audio away from it (SEG-138): then its bundle is left alone and
  /// the result is false. Runs inside `runExclusive`.
  Future<bool> _saveOpenKeepingAudio(
    SessionId id,
    String? name,
    int revision,
    int generation,
    String device,
  ) async {
    final saved = await _asSaveFailure(
      () async => await _writeCurrentRig(
        await _repository.bundlePathOf(id),
        name,
        revision,
        generation,
        device,
        write: _repository.saveKeepingAudio,
      ),
    );
    if (saved.written == null) return false;
    _savedFingerprint = saved.fingerprint;
    return true;
  }

  /// Saves what was looped over the open song apart ([_saveSongApart]), which
  /// becomes current, and returns its name. Null when nothing was looped, or
  /// the rig is the song's saved loops as they opened: the song's session
  /// changes only by a Save. Runs inside `runExclusive`.
  Future<String?> _preserveSong(
    int revision,
    int generation,
    String device,
  ) async {
    if (!_looper.state.tracks.any((t) => t.hasContent)) return null;
    final known = _savedFingerprint;
    if (known != null) {
      try {
        // What Stop mutes is no edit, so a song that only played is not one.
        if ((await _liveFingerprint()).edits == known.edits) return null;
      } on Object {
        // It cannot be compared, so it is kept.
      }
    }
    final saved = await _saveSongApart(revision, generation, device);
    if (isClosed) return saved.slug;
    emit(
      state.copyWith(
        status: SessionStatus.working,
        currentSessionId: saved.id,
        currentSessionName: saved.slug,
        sessions: saved.sessions,
        edited: false,
      ),
    );
    return saved.slug;
  }

  /// Saves the live rig as a session named after the open song and the day
  /// (`Azizam 26 Dec`), in the folder named after the setlist. Runs inside
  /// `runExclusive`.
  Future<({SessionId id, String slug, List<SessionSummary> sessions})>
  _saveSongApart(int revision, int generation, String device) async {
    final song = _openedSong!;
    final today = clock.now();
    final base = _slugOf(
      '${state.currentSessionName ?? song.id} '
      '${today.day} ${_months[today.month - 1]}',
    );
    final taken = {for (final s in await _repository.listSessions()) s.name};
    var name = base;
    for (var n = 2; taken.contains(name); n++) {
      name = '$base $n';
    }
    final saved = await _asSaveFailure(
      () => _writeNew(
        name,
        revision: revision,
        generation: generation,
        device: device,
      ),
    );
    try {
      final folder = _slugOf(song.setlist);
      if (!(await _repository.listFolders()).contains(folder)) {
        await _repository.createFolder(folder);
      }
      await _repository.moveSession(saved.id, folder: folder);
    } on Object catch (error, stack) {
      // It is saved all the same, beside the folders.
      _log.error('session: song not filed', error: error, stack: stack);
      return saved;
    }
    return (
      id: saved.id,
      slug: saved.slug,
      sessions: await _repository.listSessions(),
    );
  }

  /// The months as a song saved apart is named by, the same in every language
  /// as [automaticNamePrefix] is.
  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// Saves the outgoing rig under the next automatic name, which becomes
  /// current, and returns that name. Runs inside `runExclusive`.
  Future<String> _preserveAsNew(
    int revision,
    int generation,
    String device,
  ) async {
    final saved = await _asSaveFailure(
      () => _writeNew(
        null,
        revision: revision,
        generation: generation,
        device: device,
      ),
    );
    if (isClosed) return saved.slug;
    emit(
      state.copyWith(
        status: SessionStatus.working,
        currentSessionId: saved.id,
        currentSessionName: saved.slug,
        sessions: saved.sessions,
        edited: false,
      ),
    );
    return saved.slug;
  }

  /// Ends a Library Listen preview before an Open or a New session changes
  /// the rig (plan D10), whoever asked: the Library's buttons stop it
  /// themselves, and a control assigned New session has no Library to do it
  /// (#1910). The Library sees its preview has ended on its next poll.
  void _endListen() => _repository.stopAudition();

  /// Ends every take in progress before an Open or New session saves the
  /// outgoing rig, as the record control's Stop would (plan D8: the dialog
  /// promises the loop stays), and waits until none is capturing, so the
  /// take is saved with the rest. A take still capturing after
  /// the capture-end timeout refuses the action with
  /// [SessionError.captureInProgress] before anything else changes. Runs
  /// inside `runExclusive`.
  Future<void> _endCaptures() async {
    // An arm still waiting for its boundary (the loop top, a bar, a signal,
    // the Count-in downbeat) would fire during the save and be cleared by
    // the apply: withdraw it first, so no take can start from here on
    // (#1178 Part 4 review, D-1).
    // A Record press that waits for a Clear is the same.
    bool armed() => _looper.state.tracks.any(
      (t) =>
          t.pending ||
          t.pendingLaunch != null ||
          _looper.recordRetryPending(t.channel),
    );
    bool capturing() => _looper.state.tracks.any((t) => t.isCapturing);
    if (!armed() && !capturing()) return;
    for (final track in _looper.state.tracks) {
      if (track.pending || _looper.recordRetryPending(track.channel)) {
        _looper.cancelArm(channel: track.channel);
      }
    }
    if (_looper.state.tracks.any((t) => t.pendingLaunch != null)) {
      _looper.cancelCountIn();
    }
    for (final track in _looper.state.tracks) {
      if (track.isCapturing) _looper.stopRecordControl(channel: track.channel);
    }
    // A Stopwatch, not the wall clock: an NTP step at boot on the RTC-less
    // appliance must not shorten or stretch the wait.
    final waited = Stopwatch()..start();
    while (armed() || capturing()) {
      if (waited.elapsed > _captureEndTimeout) {
        throw const _SessionRefusal(SessionError.captureInProgress);
      }
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
  }

  /// Records the just-opened rig's fingerprint; when it cannot be taken it is
  /// unknown, and the next Open preserves (the safe side).
  Future<void> _recordOpened() async {
    try {
      _savedFingerprint = await _liveFingerprint();
    } on Object {
      _savedFingerprint = null;
    }
  }

  /// Runs a save's write and reports any failure that is not a typed
  /// session refusal as [SessionError.saveFailed], the 19/05 banner's
  /// "Could not save your current session. Nothing was changed."
  /// The write's own error and stack are logged first: the refusal keeps only
  /// the error, and the state only its text (SEG-107).
  Future<T> _asSaveFailure<T>(Future<T> Function() write) async {
    try {
      return await write();
    } on SessionException {
      rethrow;
    } on _SessionRefusal {
      rethrow;
    } on Object catch (error, stack) {
      _log.error('session: save failed', error: error, stack: stack);
      throw _SessionRefusal(SessionError.saveFailed, error);
    }
  }

  /// Captures and writes the live rig to [directory], returning the
  /// fingerprint of what it captured and whether the written manifest names
  /// any recorded audio. The fingerprint is taken before the
  /// write's own capture, so an edit landing between the two makes it older,
  /// never newer: the next Open then saves once more rather than skipping an
  /// edit. A new bundle written while the interface's setup is not known takes
  /// it from the session [setupOf].
  Future<({_RigFingerprint fingerprint, bool hasAudio})> _saveCurrentRig(
    String directory,
    String? name,
    int revision,
    int generation,
    String device, {
    SessionId? setupOf,
  }) async {
    final (:fingerprint, :written) = await _writeCurrentRig(
      directory,
      name,
      revision,
      generation,
      device,
      write:
          (
            directory, {
            required settings,
            chains = const SessionChains(),
            name,
            captureStillValid,
          }) async => await _repository.save(
            directory,
            settings: settings,
            chains: chains,
            name: name,
            captureStillValid: captureStillValid,
            setupOf: settings.interfaceKnown || setupOf == null
                ? null
                : await _repository.bundlePathOf(setupOf),
          ),
    );
    return (fingerprint: fingerprint, hasAudio: written.tracks.isNotEmpty);
  }

  /// [_saveCurrentRig]'s capture, written through [write].
  Future<({_RigFingerprint fingerprint, T written})> _writeCurrentRig<T>(
    String directory,
    String? name,
    int revision,
    int generation,
    String device, {
    required Future<T> Function(
      String directory, {
      required SessionSettings settings,
      SessionChains chains,
      String? name,
      bool Function()? captureStillValid,
    })
    write,
  }) async {
    bool stillOwned() =>
        !isClosed &&
        revision == _looper.sessionRevision &&
        generation == _looper.mixGeneration &&
        device == _looper.state.status.deviceName;
    if (!stillOwned()) {
      throw StateError('session changed before save');
    }
    final captured = await _captureSettings.capture(stillOwned: stillOwned);
    final fingerprint = _fingerprintOf(captured.settings, captured.chains);
    final written = await write(
      directory,
      chains: captured.chains,
      settings: captured.settings,
      name: name,
      captureStillValid: stillOwned,
    );
    return (fingerprint: fingerprint, written: written);
  }

  /// Opens the session [id] into the engine through the looper repository
  /// (the one apply path), makes it current, and refreshes the catalog.
  ///
  /// A session saved by an older schema is converted on open, keeping the
  /// settings it never carried at the player's current values. Once the rig
  /// is applied, the conversion is written back with the original manifest
  /// kept beside it, and the outcome carries [SessionState.conversion] so
  /// the player is told. A refused open leaves the bundle untouched.
  ///
  /// Auto-disarms and finalizes an in-progress performance-recording capture
  /// first — applying a loaded session mid-capture would otherwise pull the
  /// rug out from under it. The finalize + render run through the same path a
  /// manual disarm does; `PerformanceRecorderCubit` observes the repository's
  /// status stream, so it reflects this disarm too even though it was never
  /// the one to call it.
  ///
  /// The outgoing rig is saved first when it has changed (plan D7); opening
  /// the session that is already current does nothing.
  Future<void> open(SessionId id) {
    if (id == state.currentSessionId) return Future<void>.value();
    return _open(id);
  }

  /// Opens the session [id] as a song of the setlist named [setlist]
  /// (SEG-309): with the loops it holds when [savedLoops], and otherwise with
  /// everything set up and every track empty.
  ///
  /// What is looped over it is saved apart when another session opens, as a
  /// session named after the song and the day in a folder named after the
  /// setlist, and the song's own session changes only by a Save. A song that
  /// is already open as asked stays as it is.
  Future<void> openSong(
    SessionId id, {
    required String setlist,
    required bool savedLoops,
  }) {
    final song = _Song(id: id, setlist: setlist, empty: !savedLoops);
    // Only a session open as a song already stays as it is. One opened as no
    // song opens again, which saves its edits first: once it is a song, its
    // session changes only by a Save.
    if (_openedSong case final open?
        when open.id == id && open.empty == song.empty) {
      // Its loops go to the folder of the setlist it is played from now.
      _song = song;
      return _run(
        subject: id,
        () async => const _ActionResult(SessionOutcome.loaded),
      );
    }
    return _open(id, song: song);
  }

  /// Opens the session [copy], just made from one that could not open
  /// (SEG-58). When it does not open, it is deleted: the one it was made from
  /// has everything in it.
  Future<void> openCopy(SessionCopy copy) async {
    final id = copy.id;
    await _open(id, copy: copy);
    // Loaded, or loaded and waiting for its boot settings to be saved.
    if (state.currentSessionId == id || _pendingLoadedId == id) return;
    await discardCopy(id);
  }

  /// Deletes the session [id] that was made to be opened and is not
  /// ([openCopy]). One that cannot be deleted stays in the Library.
  Future<void> discardCopy(SessionId id) async {
    try {
      await _repository.deleteSession(id);
    } on Object catch (error, stack) {
      _log.error('session: copy not deleted', error: error, stack: stack);
    }
    await refreshSessions();
  }

  // A [copy] that is refused is deleted, so its failure is shown on no
  // session. One made from an older schema was converted as it was made.
  Future<void> _open(SessionId id, {SessionCopy? copy, _Song? song}) {
    final outgoing = _Outgoing();
    return _run(
      subject: copy == null ? id : null,
      outgoing: outgoing,
      () async {
        try {
          return await _captureSettings.runExclusive(() async {
            // The open session, opening again as a song, is saved before it is
            // read.
            final reopening = id == state.currentSessionId;
            if (reopening) {
              _endListen();
              await _endCaptures();
              await _preserveOutgoing(outgoing);
            }
            // The target is read and validated first (read-only: a refusal
            // leaves every bundle as it was), so an Open the target refuses
            // never withdraws the player's arms or Count-in, nor stops a take
            // (#1178 Part 4 lows review, 1).
            final path = await _repository.bundlePathOf(id);
            Future<OpenedSession> read() => _repository.open(
              path,
              liveSettings: _captureSettings.forConversion,
              withoutTracks: song?.empty ?? false,
            );
            var opened = await read();
            _endListen();
            await _endCaptures();
            final kept = await _preserveOutgoing(outgoing);
            // What was played while the open session was read is in its bundle
            // now, and the files read before can be gone from it (SEG-288).
            if (reopening && kept != null) opened = await read();
            final (:bundle, :conversion) = opened;
            // The header shows the manifest's name; a bundle saved before names
            // were metadata shows its directory name, as the catalog does.
            final loadedName = bundle.session.name ?? id;
            final (:sessions, :notice, :unavailable) = await _applyRig(
              id: id,
              name: loadedName,
              rig: rigFromBundle(bundle),
              fade: FadeDurations(
                defaultMs: bundle.session.defaultFadeDurationMs,
                overrides: bundle.session.trackFadeDurationOverrides,
                defaultPasses: bundle.session.defaultFadePasses,
                passOverrides: bundle.session.trackFadePassOverrides,
              ),
              backing: (
                backing: bundle.session.backing,
                clickPan: bundle.session.clickPan,
              ),
              instruments: bundle.session.instruments,
              trackNames: bundle.session.trackNames,
              path: path,
              conversion: conversion,
              converted: switch (copy?.conversion) {
                null => null,
                final made => SessionConversionNotice(
                  fromVersion: made.fromVersion,
                  // The session it was made from is the original, kept.
                  written: true,
                  changes: made.changes,
                ),
              },
            );
            _song = song;
            await _recordOpened();
            return _ActionResult(
              SessionOutcome.loaded,
              currentId: id,
              currentName: loadedName,
              sessions: sessions,
              conversion: notice,
              unavailableInstruments: unavailable,
            );
          });
        } on _SessionBootException {
          // The rig is this session's already, and a retry finishes the open.
          _song = song;
          rethrow;
        } on SessionAudioDamaged catch (error) {
          _fxPersistence.cancelSessionLoad();
          // Nothing to find for a copy that is about to go.
          if (copy != null) {
            throw StateError('the new session cannot be read: $error');
          }
          rethrow;
        } on Object {
          _fxPersistence.cancelSessionLoad();
          rethrow;
        }
      },
      reserveSessionLoad: true,
    );
  }

  /// Starts a new session (plan D9): saves the outgoing rig first when it has
  /// changed (plan D7), clears every track and its history, keeps the
  /// sound, tempo and pedal setup, and saves the empty rig at once under
  /// the next automatic name, which becomes current.
  ///
  /// The empty rig is [rigForNewLoop] of the live settings and chains,
  /// applied through the one apply path an Open uses; the transforms reset
  /// with the clear inside it. A failed preservation applies nothing. When
  /// the empty rig cannot be written after it is applied, the new session is
  /// started and current under its new name, the failure is
  /// [SessionError.newLoopNotSaved], and the first Save writes it. A take in
  /// progress is ended first and saved with the outgoing rig, as for Open.
  ///
  /// A [template] (#1513) puts its chains on its tracks in the rig applied
  /// and drops their lane chains ([rigForNewLoop]). It is checked against the
  /// effects budget on the live chains once the take has ended
  /// ([newLoopTemplateFits]); when it does not fit, nothing is applied and
  /// the failure is [SessionError.templateDoesNotFit], with the outgoing
  /// session already saved. The inputs it records are checked at the same
  /// point ([newLoopTemplateInputsExist]), and one that has gone fails with
  /// [SessionError.templateInputsChanged]. Its names are written after the
  /// apply and before the first save; a failed write keeps the loop and sets
  /// [SessionState.trackNamesNotSaved] on the outcome.
  ///
  /// With [announceKept] the outcome carries the name the outgoing rig was
  /// saved under ([SessionState.keptSessionName]). A New session asked by foot
  /// sets it: no sheet told the player the session stays (#1229, #1910).
  Future<void> newLoop({
    NewLoopTemplate? template,
    bool keepSetup = true,
    bool announceKept = false,
  }) {
    final outgoing = _Outgoing();
    return _run(outgoing: outgoing, () async {
      SessionId? reserved;
      var applied = false;
      try {
        return await _captureSettings.runExclusive(() async {
          _endListen();
          await _endCaptures();
          final saved = await _preserveOutgoing(outgoing);
          final kept = announceKept ? saved : null;
          // Checked before anything on the live rig changes, on the chains
          // as they are now: ending a take can have copied an input chain
          // onto a lane since the sheet checked.
          // Without the live setup, only the template's own chains remain,
          // which the sheet's budget check has no live chains to add to.
          if (template != null &&
              keepSetup &&
              !newLoopTemplateFits(_looper, template)) {
            throw const _SessionRefusal(SessionError.templateDoesNotFit);
          }
          if (template != null &&
              !newLoopTemplateInputsExist(_looper, template)) {
            throw const _SessionRefusal(SessionError.templateInputsChanged);
          }
          // A held momentary belongs to the outgoing rig, not to the chains
          // the new session keeps.
          _controls.releaseHeld();
          // The new session keeps the input and output settings, so they have
          // to be the open interface's.
          await _requireInterfaceSetup();
          final revision = _looper.sessionRevision;
          final generation = _looper.mixGeneration;
          final device = _looper.state.status.deviceName;
          final captured = await _captureSettings.capture(
            stillOwned: () =>
                !isClosed &&
                revision == _looper.sessionRevision &&
                generation == _looper.mixGeneration &&
                device == _looper.state.status.deviceName,
          );
          final live = _repository.liveSession(
            settings: captured.settings,
            chains: captured.chains,
          );
          final name = await _repository.nextAutomaticName(automaticNamePrefix);
          final id = reserved = await _repository.newSessionId();
          await _applyRig(
            id: id,
            name: name,
            rig: rigForNewLoop(live, template: template, keepSetup: keepSetup),
            capturedIn: (generation, device),
            fade: FadeDurations(
              defaultMs: live.defaultFadeDurationMs,
              overrides: live.trackFadeDurationOverrides,
              defaultPasses: live.defaultFadePasses,
              passOverrides: live.trackFadePassOverrides,
            ),
          );
          applied = true;
          _controls.newSessionStarted();
          var namesSaved = true;
          if (template != null) {
            try {
              await _captureSettings.installTrackNames({
                ...live.trackNames,
                ...template.names,
              });
            } on Object catch (error) {
              // The loop is started; only the names are missing.
              _log.warn('new session track names not saved: $error');
              namesSaved = false;
            }
          }
          // The outgoing rig's fingerprint no longer describes anything.
          _savedFingerprint = null;
          try {
            _savedFingerprint = (await _saveCurrentRig(
              await _repository.bundlePathOf(id),
              name,
              _looper.sessionRevision,
              _looper.mixGeneration,
              _looper.state.status.deviceName,
            )).fingerprint;
          } on Object catch (error) {
            // Not a failed save of the outgoing session, which is safe: the new
            // session is started and named, and only its empty bundle is
            // missing. The first Save writes it.
            throw _SessionRefusal(SessionError.newLoopNotSaved, error, kept);
          }
          return _ActionResult(
            SessionOutcome.newLoop,
            currentId: id,
            currentName: name,
            sessions: await _repository.listSessions(),
            trackNamesNotSaved: !namesSaved,
            keptSessionName: kept,
          );
        });
      } on _SessionBootException {
        rethrow;
      } on Object {
        if (!applied) {
          _fxPersistence.cancelSessionLoad();
          final id = reserved;
          if (id != null) await _repository.releaseSessionId(id);
        }
        rethrow;
      }
    }, reserveSessionLoad: true);
  }

  /// Applies [rig] as the session [id] named [name] through the looper
  /// repository, the one apply path Open and New session share, and makes it
  /// current. Once the rig is applied, an Open's [conversion] is written
  /// back to the bundle at [path] (#1211). Returns the catalog read before
  /// the apply and the conversion notice. Runs inside `runExclusive`.
  ///
  /// An Open's recalled [instruments] (#1197 D7) are installed before the
  /// rig, so its lanes and monitors are routed to sources that exist. Each
  /// slot stands on its own: a sound this build lacks leaves its slot silent
  /// with its definition and routes, and its name is returned in
  /// `unavailable` rather than failing the recall. A New session passes
  /// none and keeps the instruments it has.
  ///
  /// A New session's rig holds the input and output settings of the interface
  /// it was [capturedIn], an engine lifetime and a device: with another one
  /// open by now it is refused.
  ///
  /// A failure before the rig is applied changes nothing and rethrows (the
  /// instruments as they were are put back); one after it stops the engine
  /// and throws [_SessionBootException], keeping the boot image for
  /// [retryLoadedSession].
  Future<
    ({
      List<SessionSummary> sessions,
      SessionConversionNotice? notice,
      List<String> unavailable,
    })
  >
  _applyRig({
    required SessionId id,
    required String name,
    required SessionRig rig,
    required FadeDurations fade,
    (int, String)? capturedIn,
    ({SessionBacking backing, double clickPan})? backing,
    SessionInstruments? instruments,
    Map<int, String>? trackNames,
    String? path,
    SessionConversion? conversion,
    SessionConversionNotice? converted,
  }) async {
    var applied = false;
    // The apply's own failure, logged where it is caught (SEG-108).
    Object? applyFailure;
    // Whether audio comes back after a failed apply rolled back (SEG-108).
    var restartAudio = false;
    // Held from the commit point to the end of the boot (#1198 P11).
    OperationGuard? applying;
    try {
      if (rig.tracks.isNotEmpty) {
        final live = _looper.state;
        if (!live.transport.deviceRunning || !live.status.devicePresent) {
          throw StateError('audio device must be running before session load');
        }
      }
      // The session is written into the open interface's setup, so that has to
      // be the one that plays.
      await _requireInterfaceSetup();
      final generation = _looper.mixGeneration;
      final device = _looper.state.status.deviceName;
      if (!_mixSettings.interfaceKnown && device.isNotEmpty ||
          capturedIn != null && capturedIn != (generation, device)) {
        throw StateError('audio device changed before session load');
      }
      final candidate = MixSettingsSnapshot.fromRig(
        rig,
        consoleInputs: _looper.inputSetup,
      );
      if (!candidate.isValid) throw StateError('session mix is invalid');
      // The commit point: nothing has changed yet, and from here the rig
      // is being replaced. A running take is finished first, as before,
      // which the guard table allows.
      applying = _guards.enter(
        GuardKind.sessionApply,
        const GuardScope.internal(),
        purpose: applyPurpose,
      );
      final disarmed = await _performance.disarmForSessionChange();
      if (!disarmed.isOk) {
        throw StateError(
          'performance capture did not stop before session load',
        );
      }
      // What is rendered of finished takes holds memory for minutes, and would
      // take more while the loops come in. It gives way to them, and is begun
      // again once the session is open.
      if (rig.tracks.isNotEmpty) _performance.holdRender();
      final sessions = await _repository.listSessions();
      if (device.isEmpty &&
          (rig.inputPans.isNotEmpty ||
              candidate.outputSetup != const OutputSetup())) {
        throw StateError('audio device is required for this mix setup');
      }
      final checkpoint = await _mixPersistence.read(device);
      if (generation != _looper.mixGeneration ||
          device != _looper.state.status.deviceName) {
        throw StateError('audio device changed before session load');
      }
      Future<void> rollBackMix() async {
        final rollback = await _mixSettings.rollbackExclusive(
          device: device,
          checkpoint: checkpoint,
        );
        if (rollback.status == MixSettingsStatus.recoveryRequired) {
          throw MixSettingsRecoveryException(rollback);
        }
      }

      await _fxPersistence.beginSessionLoad();
      try {
        try {
          await _mixPersistence.write(device, candidate);
        } on Object {
          await rollBackMix();
          rethrow;
        }
        if (generation != _looper.mixGeneration ||
            device != _looper.state.status.deviceName) {
          await rollBackMix();
          throw StateError('audio device changed before session load');
        }
        // The controls hear a load through their own seam rather than
        // `SessionRig`, in two halves on opposite sides of the apply.
        //
        // Release first: a held momentary's state belongs on the outgoing
        // rig. After apply it would instead stamp the old values onto
        // old session's values onto the chains the new one just installed,
        // bringing a freshly loaded session up bypassed.
        try {
          _controls.releaseHeld();
        } on Object {
          await rollBackMix();
          rethrow;
        }
        // The instruments before the rig (#1197 D7), so its lanes and
        // monitors are routed to sources that exist. A failed write leaves
        // the instruments as they were.
        final previousInstruments = _captureSettings.instruments;
        var unavailable = const <String>[];
        if (instruments != null) {
          // Before any sound goes: with little memory left, one that went
          // might not come back.
          if (!await _looperHasRoom(
            rig,
            freed: () => _captureSettings.bytesToLetGo,
          )) {
            await rollBackMix();
            throw const _SessionRefusal.ofTarget(SessionError.notEnoughMemory);
          }
          _captureSettings.holdSounds();
          try {
            unavailable = await _captureSettings.installInstruments(
              instruments,
            );
          } on Object {
            await rollBackMix();
            rethrow;
          }
          if (unavailable.isNotEmpty) {
            _log.warn(
              'session: instruments without a sound: ${unavailable.join(', ')}',
            );
          }
        }
        // What failed to put the previous instruments back, if anything did.
        Future<InstrumentsRecoveryException?> restoreInstruments() async {
          if (instruments == null) return null;
          try {
            await _captureSettings.installInstruments(previousInstruments);
            return null;
          } on Object catch (error, stack) {
            _log.error(
              'session: instruments not restored',
              error: error,
              stack: stack,
            );
            return error is InstrumentsRecoveryException
                ? error
                : InstrumentsRecoveryException(error);
          }
        }

        // The last point at which the loops that play can stay. Sounds that
        // only the session before plays have been let go by now, and the new
        // ones of this one wait for its loops.
        if (!await _loopsFit(rig, soundsGo: instruments != null)) {
          final instrumentsNotRestored = await restoreInstruments();
          await rollBackMix();
          if (instrumentsNotRestored != null) throw instrumentsNotRestored;
          throw const _SessionRefusal.ofTarget(SessionError.notEnoughMemory);
        }
        // Keep transport admission closed across apply and boot storage.
        // The callback continues processing the imported, stopped tracks.
        _looper.blockStartForSessionBoot();
        try {
          await _looper.applySession(rig);
        } on Object catch (error, stack) {
          // Logged before the rollback, which can replace it (SEG-108).
          applyFailure = error;
          _log.error('session: apply failed', error: error, stack: stack);
          _looper
            ..stopEngine()
            ..clearSessionBootStartBlock();
          // Some of the rig may be live: the interface's setup is loaded
          // again when it opens.
          _mixSettings.interfaceReplaced();
          // The previous instruments first: the mix goes back to routes and
          // monitors on their sources.
          final instrumentsNotRestored = await restoreInstruments();
          await rollBackMix();
          restartAudio = true;
          if (instrumentsNotRestored != null) throw instrumentsNotRestored;
          rethrow;
        }
        applied = true;
        _captureSettings.releaseSounds();
        // Stored for no interface, its input and output settings are none's.
        if (device.isEmpty) _mixSettings.interfaceReplaced();
        if (instruments != null) _captureSettings.playFirstInstrument();
        // At once, before anything can be recorded over the opened audio.
        _repository.noteOpened(id);
        final notice = conversion == null || path == null
            ? converted
            : await _commitConversion(path, conversion);
        _pendingLoadedId = id;
        _pendingLoadedName = name;
        _pendingLoadedSessions = sessions;
        _pendingLoadedFade = fade;
        _pendingLoadedNames = trackNames != null;
        _pendingLoadedBacking = backing;
        _pendingConversion = notice;
        _pendingUnavailable = unavailable;
        // The live rig is the new session, even if boot keys fail later.
        // Do not publish loaded or tell the controls until persistence
        // and readback of the full image have finished.
        if (!isClosed) {
          emit(
            state.copyWith(
              status: SessionStatus.working,
              currentSessionId: id,
              currentSessionName: name,
              // The mark was the outgoing session's.
              edited: false,
              bootRecoveryRequired: true,
            ),
          );
        }
        await _fxPersistence.persistLoadedSession(_settings);
        await _captureSettings.installFade(fade);
        if (trackNames != null) {
          await _captureSettings.installTrackNames(trackNames);
        }
        await _installBacking(backing);
        _controls.sessionLoaded();
        _fxPersistence.completeSessionBoot();
        _looper.clearSessionBootStartBlock();
        _pendingLoadedId = null;
        _pendingLoadedName = null;
        _pendingLoadedSessions = null;
        _pendingLoadedFade = null;
        _pendingLoadedNames = false;
        _pendingLoadedBacking = null;
        _pendingConversion = null;
        _pendingUnavailable = const [];
        return (sessions: sessions, notice: notice, unavailable: unavailable);
      } on Object catch (error, stack) {
        if (!identical(error, applyFailure)) {
          _log.error(
            applied ? 'session: boot failed' : 'session: load failed',
            error: error,
            stack: stack,
          );
        }
        if (!applied) {
          _fxPersistence.cancelSessionLoad();
          if (restartAudio) _restartAudioAfterFailedApply();
          await _captureSettings.restoreBacking();
          rethrow;
        }
        _looper.stopEngine();
        // The rig is the new session's, so its names go on the tracks now and
        // not at the retry, which would undo a rename made before it.
        if (trackNames != null) {
          try {
            await _captureSettings.installTrackNames(trackNames);
          } on Object catch (error) {
            _log.warn('session track names not saved before a retry: $error');
          }
        }
        _fxPersistence.markSessionBootFailed();
        throw _SessionBootException(error);
      }
    } finally {
      _captureSettings.releaseSounds();
      _performance.resumeRender();
      applying?.release();
    }
  }

  /// Whether the memory can hold the loops of [rig], if need be without any
  /// sound and without the backing: those then take what the loops leave. They
  /// stay when the loops would not fit without them either. [soundsGo] says
  /// that some sounds are going already.
  Future<bool> _loopsFit(SessionRig rig, {required bool soundsGo}) async {
    if (soundsGo ? await _looperHasRoom(rig) : _looper.loopsFit(rig)) {
      return true;
    }
    final freed = _captureSettings.bytesToLetGo;
    if (!_looper.loopsFit(rig, freed: freed)) return false;
    _captureSettings.letMemoryGo();
    return await _looperHasRoom(rig);
  }

  /// Whether the loops of [rig] fit, with [freed] bytes more free by then. It
  /// is asked for a while: the engine lets go of an instrument's samples a few
  /// blocks after they are replaced.
  Future<bool> _looperHasRoom(SessionRig rig, {int Function()? freed}) async {
    for (var left = 50; ; left--) {
      if (_looper.loopsFit(rig, freed: freed?.call() ?? 0)) return true;
      if (left == 0) return false;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Loads the open interface's own input and output settings if they are not
  /// the live ones yet, or throws.
  Future<void> _requireInterfaceSetup() async {
    final setup = await _mixSettings.loadInterface();
    if (!setup.isOk) {
      throw StateError('interface setup not loaded: ${setup.error}');
    }
  }

  /// Opens the audio device again after an apply that failed and rolled
  /// back (SEG-108). The apply's failure stopped the engine so the
  /// half-applied rig could not sound; the start brings audio back on the
  /// emptied rig, warm, as at boot. A refused start leaves the engine
  /// stopped, which the stage reports ("Audio engine stopped").
  void _restartAudioAfterFailedApply() {
    final config = _looper.lastEngineConfig;
    if (config == null) return;
    final result = _looper.startEngine(config, warmUp: true);
    _log.info('session: audio restarted after a failed apply: ${result.name}');
  }

  /// Installs an Open's recalled backing setup and click pan (#1200 D9),
  /// loaded again stopped at 0; a New session has none and only stops the
  /// backing, keeping its prepared setup.
  Future<void> _installBacking(
    ({SessionBacking backing, double clickPan})? backing,
  ) async {
    if (backing == null) {
      _captureSettings.stopBacking();
      return;
    }
    await _captureSettings.installBacking(backing.backing, backing.clickPan);
  }

  /// Writes an applied [conversion] back to the bundle at [path] and returns
  /// what the player is told. A failure is not raised: the converted rig is
  /// already live and the original manifest is still on disk, untouched; the
  /// notice then says so instead of claiming a backup, and the next save
  /// keeps the original as the backup.
  Future<SessionConversionNotice> _commitConversion(
    String path,
    SessionConversion conversion,
  ) async {
    var written = false;
    try {
      written = await _repository.commitConversion(path, conversion);
      _log.info(
        'session converted from schema ${conversion.fromVersion}: $path; '
        '${conversion.notes.join('; ')}',
      );
    } on Object catch (error) {
      _log.warn('session conversion not written back: $path: $error');
    }
    return SessionConversionNotice(
      fromVersion: conversion.fromVersion,
      written: written,
      changes: conversion.changes,
    );
  }

  /// Retries the stopped loaded rig's exact retained boot image.
  ///
  /// Takes no `sessionApply` guard: it re-persists settings for a rig that is
  /// already applied and stopped, and never re-applies audio to the engine.
  Future<void> retryLoadedSession() => _run(
    outgoing: _pendingOutgoing,
    () => _captureSettings.runExclusive(() async {
      final id = _pendingLoadedId;
      final name = _pendingLoadedName;
      final sessions = _pendingLoadedSessions;
      final fade = _pendingLoadedFade;
      final names = _pendingLoadedNames;
      final backing = _pendingLoadedBacking;
      final conversion = _pendingConversion;
      final unavailable = _pendingUnavailable;
      if (id == null ||
          name == null ||
          sessions == null ||
          fade == null ||
          !_fxPersistence.sessionBootRecoveryRequired) {
        throw StateError('no loaded session needs boot recovery');
      }
      try {
        await _fxPersistence.retrySessionBoot();
        await _captureSettings.installFade(fade);
        // Shown since the boot failed; a rename made since then stays.
        if (names) await _captureSettings.saveTrackNames();
        await _installBacking(backing);
        _controls.sessionLoaded();
        _fxPersistence.completeSessionBoot();
        _looper.clearSessionBootStartBlock();
        _pendingLoadedId = null;
        _pendingLoadedName = null;
        _pendingLoadedSessions = null;
        _pendingLoadedFade = null;
        _pendingLoadedNames = false;
        _pendingLoadedBacking = null;
        _pendingConversion = null;
        _pendingUnavailable = const [];
        await _recordOpened();
        return _ActionResult(
          SessionOutcome.loaded,
          currentId: id,
          currentName: name,
          sessions: sessions,
          conversion: conversion,
          unavailableInstruments: unavailable,
        );
      } on Object catch (error) {
        throw _SessionBootException(error);
      }
    }),
    allowBootRecovery: true,
  );

  /// Renames session [id] to [name] (metadata only; the bundle and its audio
  /// stay where they are). If [id] is the open session, the header name
  /// follows. A name collision surfaces as [SessionError.nameCollision] (the
  /// repository is the authority).
  Future<void> renameSession(SessionId id, String name) => _run(() async {
    await _repository.renameSession(id, name);
    return _ActionResult(
      SessionOutcome.renamed,
      currentName: state.currentSessionId == id ? _slugOf(name) : null,
      sessions: await _repository.listSessions(),
    );
  });

  /// Deletes the saved session [id]. The open session is protected: deleting
  /// it is refused with [SessionError.currentSessionProtected] and nothing is
  /// removed (plan D6; the cubit is the authority, the Manage sheet's
  /// disabled row is fast feedback).
  Future<void> deleteSession(SessionId id) => _run(() async {
    if (state.currentSessionId == id) {
      throw const _SessionRefusal(SessionError.currentSessionProtected);
    }
    await _repository.deleteSession(id);
    return _ActionResult(
      SessionOutcome.deleted,
      sessions: await _repository.listSessions(),
    );
  });

  /// Duplicates the saved session [id] to a NEW session named [name] (a copy
  /// on disk under a fresh id; the open session is unchanged). A name
  /// collision surfaces as [SessionError.nameCollision] (the repository is
  /// the authority).
  Future<void> duplicateSession(SessionId id, String name) => _run(() async {
    await _repository.duplicateSession(id, name);
    return _ActionResult(
      SessionOutcome.duplicated,
      sessions: await _repository.listSessions(),
    );
  });

  /// Moves the saved session [id] into [folder], or to the root (Unfiled)
  /// when [folder] is null. Its id, name and audio stay as they are, so the
  /// open session can move too.
  Future<void> moveSession(SessionId id, {String? folder}) => _run(() async {
    await _repository.moveSession(id, folder: folder);
    return _ActionResult(
      SessionOutcome.moved,
      sessions: await _repository.listSessions(),
    );
  });

  /// Deletes the folder [name]. One that still holds a session, or an
  /// interrupted save, is refused with [SessionError.folderNotEmpty] and
  /// nothing is removed: the catalog never deletes audio as a side effect.
  Future<void> deleteFolder(String name) => _run(() async {
    await _repository.deleteFolder(name);
    return _ActionResult(
      SessionOutcome.folderDeleted,
      sessions: await _repository.listSessions(),
    );
  });

  /// Renames the folder [name] to [to]; its sessions move with it and keep
  /// their ids, so the open session stays open. A taken name surfaces as
  /// [SessionError.folderNameCollision].
  Future<void> renameFolder(String name, String to) => _run(() async {
    await _repository.renameFolder(name, to);
    return _ActionResult(
      SessionOutcome.folderRenamed,
      sessions: await _repository.listSessions(),
    );
  });

  /// Creates the folder [name]. A name a folder or session directory already
  /// has surfaces as [SessionError.folderNameCollision].
  Future<void> createFolder(String name) => _run(() async {
    await _repository.createFolder(name);
    return _ActionResult(
      SessionOutcome.folderCreated,
      sessions: await _repository.listSessions(),
    );
  });

  /// Puts session [id] on the Sessions face ([shown]) or keeps it off it
  /// (#1921). The session itself does not change: it stays in the catalog
  /// and opens from the Library either way.
  Future<void> setShownOnFace(SessionId id, {required bool shown}) =>
      _run(() async {
        final hidden = {...await _repository.readHiddenFromFace()};
        if (shown) {
          hidden.remove(id);
        } else {
          hidden.add(id);
        }
        await _repository.writeHiddenFromFace(hidden);
        return _ActionResult(
          SessionOutcome.faceListChanged,
          sessions: await _repository.listSessions(),
        );
      });

  /// The display name [name] resolves to, or throws [ArgumentError] when it
  /// sanitizes to nothing (the same rule the repository enforces).
  String _slugOf(String name) {
    final slug = sessionSlug(name);
    if (slug == null) {
      throw ArgumentError.value(name, 'name', 'not a valid session name');
    }
    return slug;
  }

  /// Runs [action] with the standard working → success/failure envelope,
  /// folding its durable-catalog changes into the next state and preserving the
  /// open session + list across the transition.
  ///
  /// [subject] is the session the action addresses; a failure carries it as
  /// [SessionState.failedSessionId], so the Library can show an Open's
  /// refusal on the session that refused and nowhere else.
  ///
  /// [outgoing] is what [action] records about the outgoing rig's save; the
  /// success and every failure carry it.
  Future<void> _run(
    Future<_ActionResult> Function() action, {
    bool allowBootRecovery = false,
    bool reserveSessionLoad = false,
    SessionId? subject,
    _Outgoing? outgoing,
  }) {
    if (_closing || isClosed) return Future<void>.value();
    final operation = _performRun(
      action,
      subject: subject,
      outgoing: outgoing,
      allowBootRecovery: allowBootRecovery,
      reserveSessionLoad: reserveSessionLoad,
    );
    _track(operation);
    return operation;
  }

  void _track(Future<void> operation) {
    late final Future<void> settled;
    settled = operation.then<void>(
      (_) => _activeOperations.remove(settled),
      onError: (Object error, StackTrace stack) =>
          _activeOperations.remove(settled),
    );
    _activeOperations.add(settled);
  }

  Future<void> _performRun(
    Future<_ActionResult> Function() action, {
    required SessionId? subject,
    required _Outgoing? outgoing,
    required bool allowBootRecovery,
    required bool reserveSessionLoad,
  }) async {
    if (!allowBootRecovery && _fxPersistence.sessionBootRecoveryRequired) {
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          failedSessionId: subject,
          error: SessionError.bootPersistence,
          errorMessage: 'session boot settings still need recovery',
          bootRecoveryRequired: true,
        ),
      );
      return;
    }
    if (!allowBootRecovery &&
        !reserveSessionLoad &&
        _fxPersistence.sessionTransitionActive) {
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          failedSessionId: subject,
          error: SessionError.unknown,
          errorMessage: 'session load is still in progress',
        ),
      );
      return;
    }
    if (reserveSessionLoad) {
      if (_fxPersistence.sessionTransitionActive) {
        emit(
          state.copyWith(
            status: SessionStatus.failure,
            failureCount: state.failureCount + 1,
            failedSessionId: subject,
            error: SessionError.unknown,
            errorMessage: 'a session load is already active',
          ),
        );
        return;
      }
      _fxPersistence.reserveSessionLoad();
    }
    emit(state.copyWith(status: SessionStatus.working));
    try {
      final result = await action();
      // Every action that re-lists the sessions re-lists the folders and
      // the sessions kept off the face too: a deleted session leaves both.
      final relisted = result.sessions != null;
      final folders = relisted ? await _listFolders() : null;
      final hiddenFromFace = relisted ? await _readHiddenFromFace() : null;
      if (isClosed) return;
      // Whether what is live is now what is on disk.
      final onDisk = switch (result.outcome) {
        SessionOutcome.saved ||
        SessionOutcome.savedAs ||
        SessionOutcome.loaded ||
        SessionOutcome.newLoop => true,
        _ => false,
      };
      emit(
        state.copyWith(
          status: SessionStatus.success,
          outcome: result.outcome,
          currentSessionId: result.currentId,
          currentSessionName: result.currentName,
          sessions: result.sessions,
          folders: folders,
          hiddenFromFace: hiddenFromFace,
          bootRecoveryRequired: false,
          conversion: result.conversion,
          trackNamesNotSaved: result.trackNamesNotSaved,
          keptSessionName: result.keptSessionName,
          savedApart: outgoing?.apart,
          droppedAudio: result.droppedAudio,
          unavailableInstruments: result.unavailableInstruments,
          unsavedChanges: onDisk ? false : null,
          // Unknown, as after an Open that could not take its fingerprint, is
          // never said to be saved.
          edited: onDisk ? _savedFingerprint == null : null,
        ),
      );
    } on _SessionRefusal catch (refusal) {
      if (isClosed) return;
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          savedApart: outgoing?.apart,
          failedSessionId: refusal.ofTarget ? subject : null,
          error: refusal.error,
          errorMessage: '${refusal.cause ?? refusal.error.name}',
          keptSessionName: refusal.keptSessionName,
        ),
      );
    } on _SessionBootException catch (error) {
      _pendingOutgoing = outgoing;
      if (isClosed) return;
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          savedApart: outgoing?.apart,
          failedSessionId: subject,
          error: SessionError.bootPersistence,
          errorMessage: '${error.cause}',
          bootRecoveryRequired: true,
        ),
      );
    } on GuardRefused catch (error) {
      // Refused at its commit by an operation in flight (#1198): nothing
      // changed, and the player is told what to wait for.
      if (isClosed) return;
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          error: SessionError.busy,
          errorMessage: '$error',
          refusedBy: error.blockers.first.kind,
          failureCount: state.failureCount + 1,
          savedApart: outgoing?.apart,
        ),
      );
    } on SessionException catch (error) {
      // Recoverable, user-facing refusals: classify so the UI can localize.
      if (isClosed) return;
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          savedApart: outgoing?.apart,
          failedSessionId: subject,
          audioToRepair: error is SessionAudioDamaged
              ? error.recordings
              : const [],
          error: _classify(error),
          takenName: error is SessionNameCollision ? error.slug : null,
          errorMessage: '$error',
        ),
      );
    } on LooperModeMismatch catch (error) {
      // The engine refused the commit: the session's lengths break its mode.
      if (isClosed) return;
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          savedApart: outgoing?.apart,
          failedSessionId: subject,
          error: SessionError.modeMismatch,
          errorMessage: '$error',
        ),
      );
    } on Object catch (error) {
      if (isClosed) return;
      emit(
        state.copyWith(
          status: SessionStatus.failure,
          failureCount: state.failureCount + 1,
          savedApart: outgoing?.apart,
          failedSessionId: subject,
          error: SessionError.unknown,
          errorMessage: '$error',
        ),
      );
    }
  }

  @override
  Future<void> close() {
    final closing = _closingFuture;
    if (closing != null) return closing;
    _closing = true;
    unawaited(_commandSub.cancel());
    if (_mixSettings.onInterfaceLoaded == _followInterface) {
      _mixSettings
        ..onInterfaceLoaded = null
        ..onPairsFollowed = null;
    }
    return _closingFuture = () async {
      await Future.wait(_activeOperations.toList());
      await super.close();
    }();
  }

  static SessionError _classify(SessionException error) => switch (error) {
    SessionUnsupportedVersion() => SessionError.unsupportedVersion,
    SessionUnconvertible() => SessionError.unconvertible,
    SessionNameCollision(folder: true) => SessionError.folderNameCollision,
    SessionNameCollision() => SessionError.nameCollision,
    SessionCorruptLayers() => SessionError.corruptLayers,
    SessionModeMismatch() => SessionError.modeMismatch,
    SessionFolderNotEmpty() => SessionError.folderNotEmpty,
    SessionAudioDamaged() => SessionError.audioDamaged,
    // Only a repair throws it, and answers it in its own sheet.
    SessionCopyLost() => SessionError.unknown,
  };
}

/// A refusal the cubit itself decides ([SessionError.currentSessionProtected])
/// or classifies ([SessionError.saveFailed], with the write's own [cause]).
class _SessionRefusal implements Exception {
  const new(this.error, [this.cause, this.keptSessionName]) : ofTarget = false;

  /// A refusal of the session that was to open.
  const new ofTarget(this.error)
    : cause = null,
      keptSessionName = null,
      ofTarget = true;

  final SessionError error;

  /// Whether it is about the session the action addressed, which the failure
  /// then names.
  final bool ofTarget;
  final Object? cause;

  /// For [SessionError.newLoopNotSaved]: the name the outgoing session was
  /// saved under, when the New session was asked to announce it.
  final String? keptSessionName;
}

/// What saving the outgoing rig did, filled in while its action runs, so that
/// a failure after the save carries it as the outcome does.
class _Outgoing {
  SavedApart? apart;
}

/// A song of a set: its session, the setlist's name, and whether it opened
/// with empty tracks.
class _Song {
  const new({required this.id, required this.setlist, required this.empty});

  final SessionId id;
  final String setlist;
  final bool empty;

  /// This song once its session was saved with what is in the rig.
  _Song saved() => _Song(id: id, setlist: setlist, empty: false);
}

class _SessionBootException implements Exception {
  const new(this.cause);

  final Object cause;
}

/// What a session action changed: its success [outcome] plus any durable
/// catalog updates to fold into the next state.
class _ActionResult {
  const new(
    this.outcome, {
    this.currentId,
    this.currentName,
    this.sessions,
    this.conversion,
    this.trackNamesNotSaved = false,
    this.keptSessionName,
    this.droppedAudio,
    this.unavailableInstruments = const [],
  });

  final SessionOutcome outcome;
  final SessionId? currentId;
  final String? currentName;
  final List<SessionSummary>? sessions;
  final SessionConversionNotice? conversion;
  final bool trackNamesNotSaved;
  final String? keptSessionName;
  final DroppedAudio? droppedAudio;
  final List<String> unavailableInstruments;
}
