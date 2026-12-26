import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/view/library_backup_view.dart';
import 'package:segno/library/view/library_eject.dart';
import 'package:segno/library/view/library_manage.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';

/// The selected session beside the list (SEG-235, `Library`): its name in
/// 56/800, its tempo, signature, loop mode and track count, a card per
/// track, when it was saved, and `Load session`, `Rename`, `Duplicate`,
/// `More…` and `Delete…`.
///
/// Selecting shows; only `Load session` loads, through [SessionCubit.open].
class LibraryPreviewCard extends StatelessWidget {
  /// Creates the selected session's side.
  const new({super.key, this.failure});

  /// The failure the page reports for the last action, shown in place of
  /// the saved line; null when there is none.
  final Widget? failure;

  @override
  Widget build(BuildContext context) {
    final library = context.select<LibraryCubit, LibraryState>(
      (c) => c.state.withoutListen,
    );
    final sessions = context.select<SessionCubit, List<SessionSummary>>(
      (c) => c.state.sessions,
    );
    // A selection the search or a folder chip hides is not shown: the side
    // never describes a row the list does not show.
    final hidden =
        library.selectedId != null &&
        !library.filter(sessions).any((s) => s.id == library.selectedId);
    return Padding(
      key: const Key('library_preview'),
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 32),
      child: switch (hidden ? null : library.selectedId) {
        // The failure line shows with nothing selected too.
        null => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LibraryPreviewNotice(
                context.l10n.libraryNoSelection,
                textKey: const Key('library_preview_nothingSelected'),
              ),
            ),
            ?failure,
          ],
        ),
        final id => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LibraryPreviewHeading(id: id),
            const SizedBox(height: 24),
            Expanded(
              child: switch (library) {
                LibraryState(:final previewError?) => LibraryPreviewNotice(
                  switch (previewError) {
                    LibraryPreviewError.unsupportedVersion =>
                      context.l10n.sessionErrorUnsupportedVersion,
                    LibraryPreviewError.unconvertible =>
                      context.l10n.sessionErrorUnconvertible,
                    LibraryPreviewError.unreadable =>
                      context.l10n.libraryPreviewUnreadable,
                  },
                  textKey: Key('library_preview_${previewError.name}'),
                ),
                LibraryState(:final preview?) => LibraryPreviewBody(
                  preview: preview,
                ),
                // The read is in flight; it takes a few milliseconds.
                _ => const SizedBox.shrink(),
              },
            ),
            if (failure case final failure?) ...[
              failure,
              const SizedBox(height: 24),
            ],
            LibraryPreviewActions(id: id),
          ],
        ),
      },
    );
  }
}

/// The selected session's name in 56/800. Drawn for a session whose
/// contents cannot be read too, so it can still be renamed, moved or
/// deleted.
class LibraryPreviewHeading extends StatelessWidget {
  /// Creates the heading for the session [id].
  const new({required this.id, super.key});

  /// The selected session.
  final SessionId id;

  @override
  Widget build(BuildContext context) {
    final name = context.select<SessionCubit, String?>(
      (c) => c.state.sessions.where((s) => s.id == id).firstOrNull?.name,
    );
    return AppText(
      name ?? id,
      key: const Key('library_preview_name'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: context.stagePalette.ink,
        fontSize: 56,
        fontWeight: FontWeight.w800,
        height: 1.05,
      ),
    );
  }
}

/// A Library side's one line when there is nothing to show.
class LibraryPreviewNotice extends StatelessWidget {
  /// Creates the notice saying [text].
  const new(this.text, {this.textKey, super.key});

  /// What the side says.
  final String text;

  /// The key of the line itself, for finding it.
  final Key? textKey;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: AppText(
      text,
      key: textKey,
      style: TextStyle(
        color: context.stagePalette.muted,
        fontSize: 22,
        height: 1.4,
      ),
    ),
  );
}

/// A read session: its facts, the open and Listen refusals that concern
/// it, a card per track and the saved line.
class LibraryPreviewBody extends StatelessWidget {
  /// Creates the body for [preview].
  const new({required this.preview, super.key});

  /// The selected session's facts.
  final SessionPreview preview;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      LibraryPreviewFacts(preview: preview),
      LibraryPreviewRefusals(id: preview.summary.id),
      const SizedBox(height: 24),
      LibraryTrackCards(preview: preview),
      const SizedBox(height: 24),
      LibrarySavedLine(at: preview.summary.modifiedAt),
      LibraryBackedUpLine(id: preview.summary.id),
    ],
  );
}

/// `Backed up to USB.` under the saved line once a backup of session [id]
/// finished, 22 in the muted colour, with Eject beside it; nothing
/// otherwise.
class LibraryBackedUpLine extends StatelessWidget {
  /// Creates the line for session [id].
  const new({required this.id, super.key});

  /// The session shown.
  final String id;

  @override
  Widget build(BuildContext context) {
    final drive = context.select<LibraryCubit, int?>(
      (c) => switch (c.state.backup) {
        LibraryBackupDone(id: final backedUp, :final generation)
            when backedUp == id =>
          generation,
        _ => null,
      },
    );
    if (drive == null) return const SizedBox.shrink();
    return Container(
      key: const Key('library_backed_up'),
      padding: const EdgeInsets.only(top: 12),
      // The button's height: the line stays put when Eject goes.
      constraints: const BoxConstraints(minHeight: 12 + 64),
      child: Row(
        children: [
          Flexible(
            child: LibraryEjectLine(
              generation: drive,
              done: context.l10n.libraryBackedUp,
              style: TextStyle(
                color: context.stagePalette.muted,
                fontSize: 22,
                height: 1.4,
              ),
            ),
          ),
          const SizedBox(width: 20),
          LibraryEjectButton(generation: drive),
        ],
      ),
    );
  }
}

/// The facts row: `96 BPM`, `4/4`, `Song mode`, `5 tracks`, 24 in the
/// muted colour with each figure bold in ink, 32 apart; then `Listen` at
/// its end when the session holds a mixdown.
class LibraryPreviewFacts extends StatelessWidget {
  /// Creates the facts of [preview].
  const new({required this.preview, super.key});

  /// The selected session's facts.
  final SessionPreview preview;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final summary = preview.summary;
    final bpm = libraryBpm(summary.tempoBpm);
    final mode = looperModeLabels(l10n)[preview.looperMode]!.label;
    final count = preview.tracks.length;
    final facts = <(String, String)>[
      if (summary.tempoBpm > 0) (l10n.libraryTempo(bpm), bpm),
      (
        '${summary.tsNum}/${summary.tsDen}',
        '${summary.tsNum}/${summary.tsDen}',
      ),
      (l10n.libraryModeFact(mode), mode),
      (l10n.libraryTrackCount(count), count > 0 ? '$count' : ''),
    ];
    final style = TextStyle(
      color: context.stagePalette.muted,
      fontSize: 24,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      children: [
        Expanded(
          child: Row(
            key: const Key('library_preview_facts'),
            children: [
              for (final (i, (text, strong)) in facts.indexed) ...[
                if (i > 0) const SizedBox(width: 32),
                Flexible(
                  child: LibraryStrongText(
                    text: text,
                    strong: strong,
                    style: style,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (preview.hasMixdown) LibraryListenControl(preview: preview),
      ],
    );
  }
}

/// What stopped the last Open of this session, and what Listen said, over
/// its tracks.
class LibraryPreviewRefusals extends StatelessWidget {
  /// Creates the refusals about the session [id].
  const new({required this.id, super.key});

  /// The selected session.
  final SessionId id;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final session = context.watch<SessionCubit>().state;
    // An Open that was refused leaves the outgoing session current. Its
    // reason shows on the session that refused, whatever the reason, and on
    // no other session; a boot recovery has its own app-wide notice.
    final refusal =
        session.status != SessionStatus.failure || session.failedSessionId != id
        ? null
        : switch (session.error) {
            SessionError.sampleRateMismatch => l10n.sessionErrorSampleRate,
            SessionError.unsupportedVersion =>
              l10n.sessionErrorUnsupportedVersion,
            SessionError.unconvertible => l10n.sessionErrorUnconvertible,
            SessionError.modeMismatch => l10n.sessionErrorModeMismatch,
            SessionError.audioDamaged => l10n.sessionErrorAudioDamaged,
            SessionError.corruptLayers => l10n.sessionLayersUnreadable(
              session.sessions.where((s) => s.id == id).firstOrNull?.name ?? '',
            ),
            // Saving the outgoing rig failed: the page's line says so.
            SessionError.bootPersistence ||
            SessionError.saveFailed ||
            SessionError.captureInProgress => null,
            _ => l10n.sessionErrorGeneric(session.errorMessage ?? ''),
          };
    final listenRefusalKind = context
        .select<LibraryCubit, LibraryListenRefusal?>(
          (c) => c.state.listenRefusal,
        );
    final truncated = context.select<LibraryCubit, bool>(
      (c) => c.state.listen?.id == id && (c.state.listen?.truncated ?? false),
    );
    final listenRefusal = switch (listenRefusalKind) {
      LibraryListenRefusal.unplayable => l10n.libraryListenFailed,
      LibraryListenRefusal.noDevice => l10n.libraryListenNoDevice,
      LibraryListenRefusal.performanceArmed => l10n.libraryListenRecording,
      LibraryListenRefusal.busy => l10n.libraryListenBusy,
      null => null,
    };
    // Nothing to play it with, or nothing to play, is red; a press that
    // waits on something else is a warning (#1562).
    final listenFailed = switch (listenRefusalKind) {
      LibraryListenRefusal.unplayable || LibraryListenRefusal.noDevice => true,
      LibraryListenRefusal.performanceArmed ||
      LibraryListenRefusal.busy ||
      null => false,
    };
    // A session this rig cannot take as it is (another rate, a newer
    // Segno) or not yet (something else in flight) is a warning; one that
    // did not load is red (#1562).
    final openFailed = switch (session.error) {
      SessionError.sampleRateMismatch ||
      SessionError.unsupportedVersion ||
      SessionError.busy => false,
      _ => true,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (refusal != null) ...[
          const SizedBox(height: 12),
          LibraryRefusalLine(
            key: const Key('library_open_refused'),
            message: refusal,
            failed: openFailed,
          ),
        ],
        if (listenRefusal != null) ...[
          const SizedBox(height: 12),
          LibraryRefusalLine(
            key: const Key('library_listen_refused'),
            message: listenRefusal,
            failed: listenFailed,
          ),
        ],
        if (truncated) ...[
          const SizedBox(height: 12),
          AppText(
            l10n.libraryListenTruncated,
            key: const Key('library_listen_truncated'),
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 20,
              height: 1.2,
            ),
          ),
        ],
      ],
    );
  }
}

/// Why the last press did nothing, in the Library's 22 px line: red when it
/// [failed], amber when it waits on something else or does not fit the rig.
class LibraryRefusalLine extends StatelessWidget {
  /// Creates the line.
  const new({required this.message, required this.failed, super.key});

  /// The reason.
  final String message;

  /// Whether something went wrong, rather than being refused for now.
  final bool failed;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: AppText(
      message,
      style: TextStyle(
        color: failed
            ? context.libraryPalette.failure
            : context.stagePalette.amber,
        fontSize: 22,
        height: 1.4,
      ),
    ),
  );
}

/// The session's tracks as 220-high cards, four to a row, 12 apart: the
/// first bank always, and the second when one of its tracks holds audio.
class LibraryTrackCards extends StatelessWidget {
  /// Creates the cards for [preview].
  const new({required this.preview, super.key});

  /// The selected session's facts.
  final SessionPreview preview;

  /// Cards to a row, as the board draws them: a bank.
  static const int perRow = TracksState.tracksPerBank;

  @override
  Widget build(BuildContext context) {
    final names = context.select<TracksCubit, List<String>>(
      (c) => c.state.namesIn(preview.trackNames),
    );
    final peaks = context.select<LibraryCubit, Map<int, List<double>>>(
      (c) => c.state.peaks,
    );
    final byChannel = {for (final t in preview.tracks) t.channel: t};
    final highest = byChannel.keys.fold(-1, math.max);
    final count = math.max(
      perRow,
      ((highest + 1 + perRow - 1) ~/ perRow) * perRow,
    );
    return Column(
      key: const Key('library_track_cards'),
      spacing: 12,
      children: [
        for (var row = 0; row < count; row += perRow)
          Row(
            spacing: 12,
            children: [
              for (var channel = row; channel < row + perRow; channel++)
                Expanded(
                  child: LibraryTrackCard(
                    key: Key('library_track_$channel'),
                    name: channel < names.length ? names[channel] : '',
                    track: byChannel[channel],
                    sampleRate: preview.sampleRate,
                    peaks: peaks[channel],
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// One track's 220-high card: its name in 22/700, its length (`4 bars`,
/// seconds without a tempo, `empty`), and a well that fills from the
/// bottom to the track's level.
class LibraryTrackCard extends StatelessWidget {
  /// Creates the card for the track named [name].
  const new({
    required this.name,
    required this.track,
    required this.sampleRate,
    this.peaks,
    super.key,
  });

  /// The track's name.
  final String name;

  /// What the session holds on it; null when nothing.
  final SessionPreviewTrack? track;

  /// The session's rate, for a length in seconds.
  final int sampleRate;

  /// The live layer's peaks, when they were read.
  final List<double>? peaks;

  /// The track's level: the mean of its live layer's peaks, 0 until they
  /// are read.
  static double levelOf(List<double>? peaks) {
    if (peaks == null || peaks.isEmpty) return 0;
    final sum = peaks.fold<double>(0, (s, p) => s + p.clamp(0.0, 1.0));
    return (sum / peaks.length).clamp(0.0, 1.0);
  }

  String _seconds(int frames) =>
      sampleRate > 0 ? (frames / sampleRate).toStringAsFixed(1) : '0';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final track = this.track;
    final length = switch (track) {
      null => l10n.libraryTrackEmpty,
      SessionPreviewTrack(:final bars) when bars > 0 =>
        '$bars ${l10n.stageBarsUnit(bars)}',
      final track =>
        '${_seconds(track.lengthFrames)} ${l10n.librarySecondsUnit}',
    };
    final level = track == null ? 0.0 : levelOf(peaks);
    return Container(
      height: 220,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.libraryPalette.cardEdge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          AppText(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
          AppText(
            length,
            maxLines: 1,
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 18,
              height: 1.2,
            ),
          ),
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.libraryPalette.well,
                borderRadius: BorderRadius.circular(8),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: FractionallySizedBox(
                    key: const Key('library_track_level'),
                    widthFactor: 1,
                    heightFactor: level,
                    child: ColoredBox(color: context.libraryPalette.level),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// `Saved yesterday, 21:40.` under the cards, 22 in the muted colour.
class LibrarySavedLine extends StatelessWidget {
  /// Creates the line for a session saved [at].
  const new({required this.at, super.key});

  /// When the session was saved; null when unknown, which draws nothing.
  final DateTime? at;

  @override
  Widget build(BuildContext context) {
    final at = this.at;
    if (at == null) return const SizedBox.shrink();
    return AppText(
      librarySavedLine(context, at),
      key: const Key('library_preview_saved'),
      style: TextStyle(
        color: context.stagePalette.muted,
        fontSize: 22,
        height: 1.4,
      ),
    );
  }
}

/// The saved line's words for a session saved [at]: today, yesterday or
/// on its date, with the time. [now] is the clock (the app's clock when
/// omitted).
String librarySavedLine(BuildContext context, DateTime at, {DateTime? now}) {
  final l10n = context.l10n;
  final current = now ?? clock.now();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(at.year, at.month, at.day);
  final time = libraryClockTime(at);
  if (day == today) return l10n.librarySavedToday(time);
  if (day == today.subtract(const Duration(days: 1))) {
    return l10n.librarySavedYesterdayAt(time);
  }
  return l10n.librarySavedOn(libraryShortDate(context, at), time);
}

/// The buttons under the selected session: `Load session` (or `Return to
/// tracks` on the open one), `Rename`, `Duplicate`, `More…`, and `Delete…`
/// at the end, which the open session cannot take. A backup of this
/// session takes the row while it runs.
class LibraryPreviewActions extends StatelessWidget {
  /// Creates the buttons for the session [id].
  const new({required this.id, super.key});

  /// The selected session.
  final SessionId id;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final session = context.watch<SessionCubit>().state;
    final summary = session.sessions.where((s) => s.id == id).firstOrNull;
    final isCurrent = id == session.currentSessionId;
    final busy = session.status == SessionStatus.working;
    final backup = context.select<LibraryCubit, LibraryBackup?>(
      (c) => c.state.backup,
    );
    if (backup case final LibraryBackupRunning running when running.id == id) {
      return LibraryBackupProgress(backup: running, savedFirst: isCurrent);
    }
    // A session this build cannot read cannot be loaded either; it can
    // still be renamed, duplicated, moved or deleted.
    final unreadable = context.select<LibraryCubit, bool>(
      (c) => c.state.previewError != null,
    );
    // One button: Load session turns into Return to tracks when the
    // selection moves onto the open session, and back.
    final load = unreadable && !isCurrent
        ? const SizedBox.shrink(key: Key('library_load_refused'))
        : LibraryButton(
            key: const Key('library_load'),
            labelKey: Key(
              isCurrent ? 'library_return_to_tracks' : 'library_open_session',
            ),
            look: LibraryButtonLook.primary,
            label: isCurrent
                ? l10n.libraryReturnToTracks
                : l10n.libraryLoadSession,
            onTap: isCurrent
                ? () => Navigator.popUntil(context, (route) => route.isFirst)
                : busy || summary == null
                ? null
                : () => unawaited(openWithConfirm(context, summary)),
          );
    final enabled = summary != null && !busy;
    return SizedBox(
      height: 64,
      child: Row(
        children: [
          // A longer word in another language shrinks the group before it
          // runs into Delete….
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  load,
                  const SizedBox(width: 12),
                  LibraryButton(
                    key: const Key('library_rename'),
                    label: l10n.sessionRename,
                    onTap: enabled
                        ? () =>
                              unawaited(renameLibrarySession(context, summary))
                        : null,
                  ),
                  const SizedBox(width: 12),
                  LibraryButton(
                    key: const Key('library_duplicate'),
                    label: l10n.sessionDuplicate,
                    onTap: enabled
                        ? () => unawaited(
                            duplicateLibrarySession(context, summary),
                          )
                        : null,
                  ),
                  const SizedBox(width: 12),
                  LibraryButton(
                    key: const Key('library_more'),
                    label: l10n.libraryMore,
                    onTap: enabled
                        ? () => unawaited(showLibraryMore(context, summary))
                        : null,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          LibraryButton(
            key: const Key('library_delete'),
            label: l10n.libraryDeleteSession,
            // The open session cannot be deleted (plan D6).
            onTap: enabled && !isCurrent
                ? () => unawaited(deleteLibrarySession(context, summary))
                : null,
          ),
        ],
      ),
    );
  }
}

/// Opens [summary] through [SessionCubit.open], asking first while any track
/// plays or captures (plan D8): `Stop playback and open <name>?` with
/// `Cancel` / `Open`. A running device with every track stopped or empty
/// is not asked; Cancel changes nothing. A [copy] was made for this Open
/// ([SessionCubit.openCopy]), and goes when it is not opened.
Future<void> openWithConfirm(
  BuildContext context,
  SessionSummary summary, {
  SessionCopy? copy,
}) async {
  final session = context.read<SessionCubit>();
  final library = context.read<LibraryCubit>();
  if (!await confirmOpenOver(context, summary.name)) {
    if (copy != null) await session.discardCopy(copy.id);
    return;
  }
  // An Open ends Listen (plan D10).
  library.stopListening();
  await (copy == null ? session.open(summary.id) : session.openCopy(copy));
}

/// Whether the session named [name] may open now: asks `Stop playback and open
/// it?` when any track plays or captures, and is true when none does.
Future<bool> confirmOpenOver(BuildContext context, String name) async {
  final l10n = context.l10n;
  final interrupts = context.read<LooperBloc>().state.tracks.any(
    (t) =>
        t.state == TrackState.playing ||
        t.isCapturing ||
        t.pending ||
        t.pendingLaunch != null,
  );
  if (!interrupts) return true;
  return await showConfirmSheet(
    context,
    title: l10n.libraryOpenInterruptTitle(name),
    body: l10n.libraryOpenInterruptBody,
    confirmLabel: l10n.libraryOpenConfirm,
  );
}

/// `Listen` (160 x 64) for the selected session, `Stop` while its preview
/// plays, with how far it has played beside it.
class LibraryListenControl extends StatelessWidget {
  /// Creates the control for [preview].
  const new({required this.preview, super.key});

  /// The selected session's facts.
  final SessionPreview preview;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final listen = context.select<LibraryCubit, LibraryListen?>(
      (c) => c.state.listen,
    );
    final playing = listen != null && listen.id == preview.summary.id;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (playing && !listen.starting) ...[
          AppText(
            l10n.libraryListenProgress(
              _clock(listen.position, listen.sampleRate),
              _clock(listen.frames, listen.sampleRate),
            ),
            key: const Key('library_listen_progress'),
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 22,
              height: 1,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 20),
        ],
        LibraryButton(
          key: const Key('library_listen'),
          fontSize: 23,
          padding: 24,
          textColor: context.libraryPalette.figure,
          icon: playing ? LucideIcons.square : LucideIcons.play,
          label: playing ? l10n.libraryListenStop : l10n.libraryListen,
          onTap: () => unawaited(context.read<LibraryCubit>().listen()),
        ),
      ],
    );
  }

  /// `m:ss` of [frames] at [sampleRate].
  static String _clock(int frames, int sampleRate) {
    final seconds = sampleRate > 0 ? frames ~/ sampleRate : 0;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}
