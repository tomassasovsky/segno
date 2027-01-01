import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart' show LooperState;
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/library/view/library_backup_view.dart';
import 'package:segno/library/view/library_list.dart';
import 'package:segno/library/view/library_manage.dart';
import 'package:segno/library/view/library_preview_card.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/library/view/new_loop_sheet.dart';
import 'package:segno/library/view/save_audio_sheet.dart';
import 'package:segno/library/view/session_repair_sheet.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/cubit/setlist_selection_cubit.dart';
import 'package:segno/setlists/view/setlists_tab.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// The full-screen Library (pen `01 CURRENT UX` 19/01): saved sessions with
/// search, folders and a preview that never loads, and the Audio section
/// (`LibAudio`) with recordings and session exports.
///
/// Provides the page's [LibraryCubit], selecting the current session, and
/// re-reads the session catalog so the list is fresh. The Audio section's
/// [LibraryAudioCubit] is created the first time that section shows.
class LibraryPage extends StatelessWidget {
  /// Creates the Library page.
  const new({this.recording, super.key});

  /// The take to show in Audio, by its directory, now and whenever it is set
  /// again; the page clears it as it takes it.
  final ValueNotifier<String?>? recording;

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (context) {
          final session = context.read<SessionCubit>();
          // The app's, which outlives the page as the copy does.
          final notices = context.read<NoticesCubit?>();
          unawaited(session.refreshSessions());
          final cubit = LibraryCubit(
            log: AppLog.sink,
            sessions: context.read<SessionRepository>(),
            storage: context.read<StorageRepository>(),
            pedal: context.read<PedalRepository>(),
            guards: context.read<GuardRegistry>(),
            onRestoreEndedAway: ({required restored}) {
              if (restored) {
                if (!session.isClosed) unawaited(session.refreshSessions());
                return;
              }
              if (notices == null || notices.isClosed) return;
              notices.show(
                Notice(
                  id: AppNoticeId.restoreFailed,
                  tone: NoticeTone.warning,
                  title: (l10n) => l10n.libraryRestoreFailed,
                ),
              );
            },
          );
          if (session.state.currentSessionId case final current?) {
            unawaited(cubit.select(current));
          }
          return cubit;
        },
      ),
      BlocProvider(
        create: (context) => LibraryAudioCubit(
          performance: context.read<PerformanceRepository>(),
          sessions: context.read<SessionRepository>(),
          storage: context.read<StorageRepository>(),
          guards: context.read<GuardRegistry>(),
        ),
      ),
      BlocProvider(create: (_) => SetlistSelectionCubit()),
    ],
    child: LibraryView(recording: recording),
  );
}

/// The Library's frame: the topbar with the section tab and Stage, the
/// title row with the location segment and New session, the Sessions tab, and
/// under it the line that reports a failed action (pen 19/05).
///
/// A footswitch press returns to Tracks, as Stage does (plan D14). After
/// every catalog action the selection is re-read: a Save as or an automatic
/// save selects the new current session, and a deleted selection falls back
/// to the current one.
///
/// The 19/05 line reports only failures of actions taken while this page is
/// open. A failure other than a save is dropped once another row is
/// selected; a failed save stays until a later action, as it stays true.
class LibraryView extends StatefulWidget {
  /// Creates the Library view.
  const new({this.recording, super.key});

  /// See [LibraryPage.recording].
  final ValueNotifier<String?>? recording;

  @override
  State<LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends State<LibraryView> {
  /// The failure the line does not show ([SessionState.failureCount]): the
  /// one the page opened onto, or one a later selection moved past.
  late int _dismissed = context.read<SessionCubit>().state.failureCount;

  @override
  void initState() {
    super.initState();
    widget.recording?.addListener(_showRecording);
    _showRecording();
  }

  @override
  void dispose() {
    widget.recording?.removeListener(_showRecording);
    super.dispose();
  }

  void _showRecording() {
    final path = widget.recording?.value;
    if (path == null) return;
    widget.recording!.value = null;
    context.read<LibraryCubit>().showSection(LibrarySection.audio);
    unawaited(context.read<LibraryAudioCubit>().showRecording(path));
  }

  void _toTracks() => Navigator.popUntil(context, (route) => route.isFirst);

  void _reselect(BuildContext context, SessionState session) {
    final library = context.read<LibraryCubit>();
    if (library.state.folderFilter case FolderSessions(:final folder)
        when !session.folders.contains(folder)) {
      // The chip's folder was renamed or deleted.
      library.filterFolder(const AllSessions());
    }
    final selected = library.state.selectedId;
    final current = session.currentSessionId;
    final SessionId? next;
    // A session saved apart (SEG-138) is not what the player asked for: the
    // one being backed up stays selected.
    if (session.outcome == SessionOutcome.loaded ||
        (session.outcome == SessionOutcome.savedAs &&
            session.savedApart == null)) {
      next = current;
    } else if (selected != null &&
        session.sessions.any((s) => s.id == selected)) {
      next = selected;
    } else {
      next = current;
    }
    if (next == null) {
      library.clearSelection();
    } else {
      unawaited(library.select(next));
    }
  }

  Future<void> _repair(BuildContext context, SessionState session) async {
    final id = session.failedSessionId;
    // A sheet already over the page is answered first.
    if (id == null || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final name = session.sessions.where((s) => s.id == id).firstOrNull?.name;
    final cubit = context.read<SessionCubit>();
    final toOpen = await showSessionRepair(
      context,
      id: id,
      name: name ?? id,
      recordings: session.audioToRepair,
      liveSettings: context.read<SessionSettingsCoordinator>().forConversion,
    );
    if (toOpen == null) return;
    final copy = toOpen.id == id ? null : toOpen;
    if (!context.mounted) {
      if (copy != null) await cubit.discardCopy(copy.id);
      return;
    }
    // Asked again here: a track may have started while the copies were found.
    await openWithConfirm(
      context,
      SessionSummary(id: toOpen.id, name: name ?? id),
      copy: copy,
    );
  }

  void _dismissOnSelection(BuildContext context, LibraryState _) {
    final session = context.read<SessionCubit>().state;
    if (libraryFailureOf(session) case final failure?
        when failure != LibraryFailure.saveFailed) {
      setState(() => _dismissed = session.failureCount);
    }
  }

  /// Shows [section]: Audio reads its lists afresh each time it shows, and
  /// leaving it ends its Listen.
  void _show(BuildContext context, LibrarySection section) {
    final library = context.read<LibraryCubit>();
    if (library.state.section == section) return;
    if (section == LibrarySection.audio) {
      unawaited(context.read<LibraryAudioCubit>().load());
    } else {
      context.read<LibraryAudioCubit>().stopPreview();
    }
    library.showSection(section);
  }

  @override
  Widget build(BuildContext context) {
    final section = context.select<LibraryCubit, LibrarySection>(
      (c) => c.state.section,
    );
    final session = context.watch<SessionCubit>().state;
    final failure = session.failureCount == _dismissed
        ? null
        : libraryFailureOf(session);
    final failureLine = failure == null
        ? null
        : LibraryFailureLine(failure: failure, refusedBy: session.refusedBy);
    return MultiBlocListener(
      listeners: [
        BlocListener<LibraryCubit, LibraryState>(
          listenWhen: (previous, current) =>
              !previous.dismissalRequested && current.dismissalRequested,
          listener: (context, _) => _toTracks(),
        ),
        BlocListener<LibraryCubit, LibraryState>(
          listenWhen: (previous, current) =>
              previous.selectedId != current.selectedId,
          listener: _dismissOnSelection,
        ),
        BlocListener<SessionCubit, SessionState>(
          listenWhen: (previous, current) =>
              previous.status != current.status &&
              current.status == SessionStatus.success,
          listener: _reselect,
        ),
        // A backup's questions: which drive; and pen 34's: a backup already
        // on the drive, an interruption, no drive.
        BlocListener<LibraryCubit, LibraryState>(
          listenWhen: (previous, current) =>
              previous.backup != current.backup &&
              (current.backup is LibraryBackupChoosingDrive ||
                  current.backup is LibraryBackupConflict ||
                  current.backup is LibraryBackupInterrupted),
          listener: (context, state) =>
              unawaited(showLibraryBackupQuestion(context, state.backup!)),
        ),
        // New files go to the drive: why it did not eject before is old.
        BlocListener<LibraryCubit, LibraryState>(
          listenWhen: (previous, current) =>
              previous.backup is! LibraryBackupRunning &&
              current.backup is LibraryBackupRunning,
          listener: (context, state) {
            if (state.backup case LibraryBackupRunning(:final generation)) {
              context.read<StorageCubit>().forgetEjectFailure(generation);
            }
          },
        ),
        // A restore added a session: the catalog shows it.
        BlocListener<LibraryCubit, LibraryState>(
          listenWhen: (previous, current) =>
              previous.restoredId != current.restoredId &&
              current.restoredId != null,
          listener: (context, _) =>
              unawaited(context.read<SessionCubit>().refreshSessions()),
        ),
        // A track that starts recording ends Listen in both sections (plan
        // D10).
        BlocListener<LooperBloc, LooperState>(
          listenWhen: trackStartedCapturing,
          listener: (context, _) {
            final library = context.read<LibraryCubit>()..stopListening();
            if (library.state.section == LibrarySection.audio) {
              context.read<LibraryAudioCubit>().stopPreview();
            }
          },
        ),
        // A new session is played on the stage (19/06), which names it; one
        // that started but could not be saved yet goes there too, where the
        // stage says so.
        BlocListener<SessionCubit, SessionState>(
          listenWhen: (previous, current) =>
              previous.status != current.status &&
              ((current.status == SessionStatus.success &&
                      current.outcome == SessionOutcome.newLoop) ||
                  current.error == SessionError.newLoopNotSaved),
          listener: (_, _) => _toTracks(),
        ),
        // A session with missing or damaged recordings asks for copies of
        // them, and opens once it has them (SEG-58).
        BlocListener<SessionCubit, SessionState>(
          listenWhen: (previous, current) =>
              previous.failureCount != current.failureCount &&
              current.error == SessionError.audioDamaged,
          listener: (context, state) => unawaited(_repair(context, state)),
        ),
        // The 19/05 line says when Internal is nearly full, and its space is
        // read on occasions only: read it as a save fails (SEG-174).
        BlocListener<SessionCubit, SessionState>(
          listenWhen: (previous, current) =>
              previous.failureCount != current.failureCount &&
              current.error == SessionError.saveFailed,
          listener: (context, _) =>
              unawaited(context.read<StorageCubit>().refresh()),
        ),
      ],
      // The listeners hold in every section: a footswitch, a recording
      // track and a New session act the same from Audio.
      child: Material(
        type: MaterialType.transparency,
        child: ColoredBox(
          color: context.stagePalette.band,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox.fromSize(
                key: const Key('library_page'),
                size: kLibraryCanvas,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NoticeBar(
                      restingRule: context.stagePalette.bandRule,
                      // The backup shows its progress on the Library's own
                      // view and card, not twice.
                      leaves: const {AppNoticeId.backup},
                      child: LibraryHeader(
                        leading: LibraryHeaderButton.close(
                          key: const Key('library_close'),
                          semanticLabel: context.l10n.close,
                          onTap: _toTracks,
                        ),
                        title: Row(
                          children: [
                            LibrarySectionTabs(
                              onShow: (s) => _show(context, s),
                            ),
                            const SizedBox(width: 24),
                            // The app's messages (#1562), in the band.
                            const Expanded(
                              child: NoticeBarMessage(
                                twoLines: true,
                                leaves: {AppNoticeId.backup},
                              ),
                            ),
                          ],
                        ),
                        trailing: switch (section) {
                          LibrarySection.sessions => const [
                            LibrarySessionSearch(),
                            LibraryNewSessionButton(),
                          ],
                          LibrarySection.setlists => const [
                            SetlistHeaderActions(),
                          ],
                          LibrarySection.audio => const [
                            LibraryAudioSearch(),
                            LibrarySaveAudioButton(),
                          ],
                        },
                      ),
                    ),
                    Expanded(
                      child: switch (section) {
                        LibrarySection.sessions => Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const LibrarySessionList(),
                            Expanded(
                              child: LibraryPreviewCard(failure: failureLine),
                            ),
                          ],
                        ),
                        LibrarySection.setlists => SetlistsTab(
                          failure: failureLine,
                        ),
                        LibrarySection.audio => const LibraryAudioTab(),
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether any track of [current] is capturing that was not in [previous]:
/// a second track entering recording while a first one records counts too
/// (plan D10, "any track entering recording").
bool trackStartedCapturing(LooperState previous, LooperState current) {
  for (final track in current.tracks) {
    if (!track.isCapturing) continue;
    final before = previous.tracks
        .where((t) => t.channel == track.channel)
        .firstOrNull;
    if (before == null || !before.isCapturing) return true;
  }
  return false;
}

/// The header's titles, `Sessions`, `Setlists` and `Audio`, 36/800 and 28 apart:
/// the section on screen in ink, the others muted, a tap away.
class LibrarySectionTabs extends StatelessWidget {
  /// Creates the titles; [onShow] switches the section.
  const new({required this.onShow, super.key});

  /// Shows a section.
  final ValueChanged<LibrarySection> onShow;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final section = context.select<LibraryCubit, LibrarySection>(
      (c) => c.state.section,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LibrarySectionTitle(
          key: const Key('library_tab_sessions'),
          label: l10n.librarySessions,
          shown: section == LibrarySection.sessions,
          onTap: () => onShow(LibrarySection.sessions),
        ),
        const SizedBox(width: 28),
        LibrarySectionTitle(
          key: const Key('library_tab_setlists'),
          label: l10n.setlists,
          shown: section == LibrarySection.setlists,
          onTap: () => onShow(LibrarySection.setlists),
        ),
        const SizedBox(width: 28),
        LibrarySectionTitle(
          key: const Key('library_tab_audio'),
          label: l10n.libraryAudio,
          shown: section == LibrarySection.audio,
          onTap: () => onShow(LibrarySection.audio),
        ),
      ],
    );
  }
}

/// The header's `Search sessions`.
class LibrarySessionSearch extends StatelessWidget {
  /// Creates the field.
  const new({super.key});

  @override
  Widget build(BuildContext context) => LibrarySearchField(
    key: const Key('library_search'),
    label: context.l10n.librarySearchSessions,
    query: context.select<LibraryCubit, String>((c) => c.state.query),
    onSearch: context.read<LibraryCubit>().search,
  );
}

/// One of the header's section titles, a tap target as tall as the header's
/// buttons.
class LibrarySectionTitle extends StatelessWidget {
  /// Creates the title [label].
  const new({
    required this.label,
    required this.shown,
    required this.onTap,
    super.key,
  });

  /// The section's name.
  final String label;

  /// Whether its section is on screen.
  final bool shown;

  /// Shows its section.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: shown,
    label: label,
    excludeSemantics: true,
    child: LoopFocusable(
      radius: 12,
      onActivate: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          height: 64,
          child: Center(
            widthFactor: 1,
            child: LibraryTitle(label, muted: !shown),
          ),
        ),
      ),
    ),
  );
}

/// The failures the Library reports on its 19/05 line.
enum LibraryFailure {
  /// A save failed: the pen's "Could not save your current session. Nothing
  /// was changed."
  saveFailed,

  /// The open session was asked to be deleted.
  deleteCurrentRefused,

  /// A folder that still holds sessions was asked to be deleted.
  folderNotEmpty,

  /// An Open or New session ended a take that did not finish in time.
  captureInProgress,

  /// A New session started but could not be saved yet.
  newLoopNotSaved,

  /// A New session with Ed's setup no longer fit the effects budget.
  templateDoesNotFit,

  /// An input a New session with Ed's setup records has gone.
  templateInputsChanged,

  /// A session needs more memory than the device has.
  notEnoughMemory,

  /// A session was to be given a name another one has.
  nameTaken,

  /// A folder was to be given a name that is taken.
  folderNameTaken,

  /// Any other catalog action failed.
  actionFailed,

  /// Refused at its commit because another operation is in flight (the
  /// guard table, #1198); the line names what to wait for.
  busy,
}

/// What the Library says about the last session action's failure, or null
/// when there is nothing to say here: an Open's refusal shows on the preview
/// card of the session that refused, and a boot recovery has its own
/// app-wide notice.
LibraryFailure? libraryFailureOf(SessionState state) {
  if (state.status != SessionStatus.failure) return null;
  // A save that failed before an Open (plan D7) is still a failed save.
  if (state.error == SessionError.saveFailed) return LibraryFailure.saveFailed;
  // The outgoing take, not the target, stopped an Open.
  if (state.error == SessionError.captureInProgress) {
    return LibraryFailure.captureInProgress;
  }
  if (state.failedSessionId != null) return null;
  return switch (state.error) {
    SessionError.bootPersistence => null,
    // The stage's own Undo failed; the stage says so.
    SessionError.audioNotRestored => null,
    SessionError.unsupportedVersion ||
    SessionError.unconvertible ||
    SessionError.audioDamaged ||
    SessionError.modeMismatch => LibraryFailure.actionFailed,
    SessionError.saveFailed => LibraryFailure.saveFailed,
    SessionError.currentSessionProtected => LibraryFailure.deleteCurrentRefused,
    SessionError.folderNotEmpty => LibraryFailure.folderNotEmpty,
    SessionError.busy => LibraryFailure.busy,
    SessionError.captureInProgress => LibraryFailure.captureInProgress,
    SessionError.newLoopNotSaved => LibraryFailure.newLoopNotSaved,
    SessionError.templateDoesNotFit => LibraryFailure.templateDoesNotFit,
    SessionError.templateInputsChanged => LibraryFailure.templateInputsChanged,
    SessionError.notEnoughMemory => LibraryFailure.notEnoughMemory,
    SessionError.nameCollision => LibraryFailure.nameTaken,
    SessionError.folderNameCollision => LibraryFailure.folderNameTaken,
    SessionError.corruptLayers ||
    SessionError.unknown => LibraryFailure.actionFailed,
    // No failure is classified: nothing to say.
    null => null,
  };
}

/// The pen's 19/05 line under the layout: "Could not save your current
/// session. Nothing was changed." for a failed save, and the same place for
/// any other failed catalog action.
class LibraryFailureLine extends StatelessWidget {
  /// Creates the line for [failure].
  const new({required this.failure, this.refusedBy, super.key});

  /// What failed.
  final LibraryFailure failure;

  /// For [LibraryFailure.busy]: the operation that refused the action.
  final GuardKind? refusedBy;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final message = switch (failure) {
      LibraryFailure.saveFailed => librarySaveFailedText(
        l10n,
        lowInternalSpace: context.select<StorageCubit, bool>(
          (c) => c.state.lowInternalSpace,
        ),
      ),
      LibraryFailure.deleteCurrentRefused => l10n.libraryDeleteCurrentRefused,
      LibraryFailure.folderNotEmpty => l10n.libraryFolderNotEmpty,
      LibraryFailure.captureInProgress => l10n.libraryTakeStillRunning,
      LibraryFailure.newLoopNotSaved => l10n.sessionNewLoopNotSaved(
        context.read<SessionCubit>().state.currentSessionName ?? '',
      ),
      LibraryFailure.templateDoesNotFit => l10n.sessionTemplateDoesNotFit,
      LibraryFailure.templateInputsChanged => l10n.sessionTemplateInputsChanged,
      LibraryFailure.notEnoughMemory => l10n.sessionNotEnoughMemory,
      LibraryFailure.nameTaken => l10n.sessionNameDuplicate(
        context.read<SessionCubit>().state.takenName ?? '',
      ),
      LibraryFailure.folderNameTaken => l10n.libraryFolderNameTaken(
        context.read<SessionCubit>().state.takenName ?? '',
      ),
      LibraryFailure.actionFailed => l10n.libraryActionFailed,
      LibraryFailure.busy => l10n.operationBusy(refusedBy?.name ?? 'other'),
    };
    return Semantics(
      liveRegion: true,
      child: AppText(
        message,
        key: const Key('library_failure'),
        style: TextStyle(
          color: context.libraryPalette.failure,
          fontSize: 22,
          height: 1.4,
        ),
      ),
    );
  }
}

/// The header's `+ New session`, which asks first and is inert while
/// another session action runs.
class LibraryNewSessionButton extends StatelessWidget {
  /// Creates the button.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final busy = context.select<SessionCubit, bool>(
      (c) => c.state.status == SessionStatus.working,
    );
    return LibraryButton(
      key: const Key('library_new_loop'),
      look: LibraryButtonLook.primary,
      label: context.l10n.libraryNewSessionButton,
      onTap: busy ? null : () => unawaited(startNewLoop(context)),
    );
  }
}
