import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_audio_tab.dart' show audioClock;
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// Asks for a copy of each of [recordings], which stopped the session [id]
/// from opening (SEG-58), and puts them in place, or makes a new session
/// without the ones that have none. Gives the session to open; Cancel, or a
/// tap outside, changes nothing and gives null. [liveSettings] fills in what a
/// session of an older schema did not hold.
Future<SessionCopy?> showSessionRepair(
  BuildContext context, {
  required SessionId id,
  required String name,
  required List<AudioToRepair> recordings,
  required Future<SessionSettings> Function() liveSettings,
}) {
  final sessions = context.read<SessionRepository>();
  final storage = context.read<StorageRepository>();
  return showSystemSheet<SessionCopy>(
    context,
    builder: (_) => BlocProvider(
      create: (_) => SessionRepairCubit(
        sessions: sessions,
        storage: storage,
        id: id,
        recordings: recordings,
        liveSettings: liveSettings,
      ),
      child: SessionRepairSheet(name: name),
    ),
  );
}

/// The sheet: the recordings to find, and the copies found of one of them.
/// Both are the same size, so the sheet never moves.
class SessionRepairSheet extends StatelessWidget {
  /// Creates the sheet for the session [name].
  const new({required this.name, super.key});

  /// The session's name.
  final String name;

  /// Closes this sheet to open [session], whatever opened over it meanwhile.
  /// One that was closed from outside, as a footswitch does, opens nothing.
  static void _close(BuildContext context, SessionCopy session) {
    final route = ModalRoute.of(context)!;
    if (!route.isActive) return;
    context.read<SessionRepairCubit>().handOver();
    final navigator = Navigator.of(context);
    route.isCurrent
        ? navigator.pop(session)
        : navigator.removeRoute(route, session);
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SessionRepairCubit>();
    return BlocConsumer<SessionRepairCubit, SessionRepairState>(
      listenWhen: (previous, current) => previous.toOpen != current.toOpen,
      listener: (context, state) => _close(context, state.toOpen!),
      builder: (context, state) => PopScope(
        // While the copies are written nothing closes the sheet: the session
        // would not open after they land.
        canPop: !state.repairing && state.finding == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !state.repairing) cubit.back();
        },
        child: AnimatedSwitcher(
          duration: kSystemPageFade,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeOut,
          layoutBuilder: (current, previous) => Stack(
            children: [
              for (final page in [...previous, ?current])
                IgnorePointer(
                  key: page.key,
                  ignoring: page != current,
                  child: ExcludeFocus(excluding: page != current, child: page),
                ),
            ],
          ),
          child: switch (state.finding) {
            null => SessionRepairList(
              key: const Key('session_repair_list'),
              name: name,
              state: state,
            ),
            final recording => SessionRepairCopies(
              key: const Key('session_repair_copies'),
              recording: recording,
              copies: state.copies,
            ),
          },
        ),
      ),
    );
  }
}

/// What the sheet shows between its title and its buttons: a [heading], a
/// [line] under it and [rows] that scroll, at one height whatever they hold.
class SessionRepairBody extends StatelessWidget {
  /// Creates the body.
  const new({
    required this.heading,
    required this.line,
    required this.rows,
    this.failed = false,
    super.key,
  });

  /// What the rows are about.
  final Widget heading;

  /// What to do, or what went wrong.
  final String line;

  /// Whether [line] says what went wrong.
  final bool failed;

  /// The rows, or one line in their place.
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      heading,
      const SizedBox(height: 16),
      SizedBox(
        height: 68,
        child: Semantics(
          liveRegion: true,
          child: AppText(
            line,
            key: const Key('session_repair_line'),
            maxLines: 2,
            style: TextStyle(
              color: failed
                  ? context.libraryPalette.failure
                  : context.stagePalette.muted,
              fontSize: 24,
              height: 1.4,
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(
        height: SessionRepairRow.height * 4,
        child: SheetScrollFade(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            ),
          ),
        ),
      ),
    ],
  );
}

/// A row: what it is, a line about it, and its button or word at the end.
class SessionRepairRow extends StatelessWidget {
  /// Creates the row.
  const new({
    required this.title,
    required this.detail,
    this.trailing,
    super.key,
  });

  /// The row's height.
  static const double height = 96;

  /// What it is.
  final String title;

  /// About it.
  final String detail;

  /// At its end.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Container(
    height: height,
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: context.stagePalette.divider, width: 2),
      ),
    ),
    child: Row(
      spacing: 18,
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              AppText(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SheetNameRow.style(context),
              ),
              AppText(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 22,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// The recordings to find, each with `Find audio` or `Ready`.
class SessionRepairList extends StatelessWidget {
  /// Creates the list for the session [name].
  const new({required this.name, required this.state, super.key});

  /// The session's name.
  final String name;

  /// What is found so far.
  final SessionRepairState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SessionRepairCubit>();
    final failure = state.failure;
    final offered = state.offered;
    return SystemSheet(
      width: 1100,
      title: l10n.sessionRepairTitle,
      actions: [
        SystemButton(
          key: const Key('session_repair_cancel'),
          label: l10n.cancel,
          autofocus: true,
          onPressed: state.repairing ? null : () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SystemMorphButton(
          key: const Key('session_repair_open'),
          label: state.repairing
              ? l10n.sessionRepairCopying
              : offered != null
              ? l10n.sessionRepairOpenWithout
              : l10n.sessionRepairTitle,
          onPressed: state.repairing
              ? null
              : state.ready
              ? () => unawaited(cubit.repair())
              : offered != null
              ? () => unawaited(cubit.openWithout())
              : null,
        ),
      ],
      child: SessionRepairBody(
        heading: Row(
          spacing: 24,
          children: [
            Expanded(child: SheetNameRow(name)),
            AppText(
              state.ready
                  ? l10n.sessionRepairReady
                  : l10n.sessionRepairToFind(state.toFind),
              key: const Key('session_repair_count'),
              style: SheetNameRow.style(context),
            ),
          ],
        ),
        failed: failure != null,
        line: switch (failure) {
          null when offered != null =>
            '${sessionWithoutText(l10n, offered)}\n'
                '${l10n.sessionRepairNewSession}',
          null when state.searching => l10n.sessionRepairSearching,
          null => l10n.sessionRepairStays,
          // The button is still there, so what it does stays too.
          final failure when offered != null =>
            '${sessionRepairFailureText(l10n, failure)}\n'
                '${sessionWithoutText(l10n, offered)}',
          final failure => sessionRepairFailureText(l10n, failure),
        },
        rows: [
          for (final (i, recording) in state.recordings.indexed)
            SessionRepairRow(
              key: Key('session_repair_$i'),
              title: recording.places
                  .map((place) => audioPlaceText(l10n, place))
                  .join(', '),
              detail: recording.identity == null
                  ? l10n.sessionRepairUnverified
                  : state.isLost(recording)
                  ? l10n.sessionRepairLost
                  : switch (recording.problem) {
                      AudioProblem.missing => l10n.sessionRepairMissing,
                      AudioProblem.damaged => l10n.sessionRepairDamaged,
                    },
              trailing: state.chosen.containsKey(recording)
                  ? AppText(
                      l10n.sessionRepairRowReady,
                      style: SheetNameRow.style(context),
                    )
                  : state.isLost(recording)
                  ? null
                  : SystemButton(
                      key: Key('session_repair_find_$i'),
                      label: l10n.sessionRepairFind,
                      onPressed: state.repairing
                          ? null
                          : () => unawaited(cubit.find(recording)),
                    ),
            ),
        ],
      ),
    );
  }
}

/// The intact copies found of [recording], to choose from.
class SessionRepairCopies extends StatelessWidget {
  /// Creates the list; null [copies] are still being looked for.
  const new({required this.recording, required this.copies, super.key});

  /// The recording looked for.
  final AudioToRepair recording;

  /// Its copies.
  final List<AudioCopy>? copies;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SessionRepairCubit>();
    final identity = recording.identity!;
    final length = audioClock(
      Duration(seconds: identity.frames ~/ identity.sampleRate),
    );
    return SystemSheet(
      width: 1100,
      title: l10n.sessionRepairFindTitle,
      actions: [
        SystemButton(
          key: const Key('session_repair_back'),
          label: l10n.boardBack,
          autofocus: true,
          onPressed: cubit.back,
        ),
      ],
      child: SessionRepairBody(
        heading: SheetNameRow(audioPlaceText(l10n, recording.places.first)),
        line: switch (copies) {
          null => l10n.sessionRepairSearching,
          [] => l10n.sessionRepairNone,
          _ => l10n.sessionRepairChoose,
        },
        rows: [
          for (final (i, copy) in (copies ?? const <AudioCopy>[]).indexed)
            SessionRepairRow(
              key: Key('session_repair_copy_$i'),
              title: copy.sessionName ?? l10n.sessionRepairUnfinished,
              detail: copy.onDrive
                  ? l10n.sessionRepairOnUsb(length)
                  : l10n.sessionRepairOnInternal(length),
              trailing: SystemButton(
                key: Key('session_repair_use_$i'),
                label: l10n.sessionRepairUse,
                onPressed: () => cubit.choose(copy),
              ),
            ),
        ],
      ),
    );
  }
}

/// `Track 2 · Original`, `Track 2 · Layer 3`: where [place] is, the lane
/// named past the first.
String audioPlaceText(AppLocalizations l10n, AudioPlace place) => [
  l10n.controlTrackSwitchName(place.channel + 1),
  if (place.lane > 0) l10n.sessionRepairLane(place.lane + 1),
  if (place.layer == 0)
    l10n.sessionRepairOriginal
  else
    l10n.sessionRepairLayer(place.layer + 1),
  if (place.heard) l10n.sessionRepairHeard,
].join(' · ');

/// Why nothing was opened.
String sessionRepairFailureText(
  AppLocalizations l10n,
  SessionRepairFailure failure,
) => switch (failure) {
  SessionRepairFailure.copyGone => l10n.sessionRepairCopyGone,
  SessionRepairFailure.busy => l10n.operationBusy('other'),
  SessionRepairFailure.failed => l10n.sessionRepairFailed,
};

/// Which tracks play less in a session opened without its lost recordings.
String sessionWithoutText(AppLocalizations l10n, SessionWithoutAudio without) {
  String tracks(List<int> channels) =>
      channels.map((channel) => channel + 1).join(', ');
  final SessionWithoutAudio(:empty, :less) = without;
  return [
    if (empty.isNotEmpty)
      l10n.sessionRepairEmptyTracks(empty.length, tracks(empty)),
    if (less.isNotEmpty)
      l10n.sessionRepairLessTracks(less.length, tracks(less)),
    if (empty.isEmpty && less.isEmpty) l10n.sessionRepairAllPlay,
  ].join(' ');
}
