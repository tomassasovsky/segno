import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';

/// The Sessions foot mode on the stage (`STAGE / Sessions foot mode`): the
/// loops stay on top, short, and keep playing; under them a line names the
/// page, and each track pedal's session sits at the foot of its column. A
/// press shows a session, a Hold opens it.
class FootSessionsView extends StatelessWidget {
  /// Creates a [FootSessionsView].
  const new({super.key});

  /// The height of the loops on top.
  static const double loopsHeight = 220;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final projection = context.select<ControlCubit, FootSessionsProjection>(
      (cubit) => projectFootSessions(
        cubit.state.sessionCatalogue,
        cubit.state.footSessions,
      ),
    );
    final setlist = context.select<ControlCubit, FootSetlist?>(
      (cubit) => cubit.state.sessionCatalogue.setlist,
    );
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank.clamp(0, 1),
    );
    final l10n = context.l10n;
    final contacts = FootContacts(
      pressed: control.footSessionsPressed,
      released: control.footSessionsReleased,
      cancelled: control.footSessionsCancelled,
      activate: control.activateFootSessionsPedal,
    );
    FootPedal strip(FootSessionsPedal pedal) => FootPedal(
      button: pedal.button,
      press: switch (pedal.role) {
        FootSessionsRole.save => l10n.footSessionsSave,
        FootSessionsRole.previousPage => l10n.footSessionsPreviousPage,
        FootSessionsRole.nextPage => l10n.footSessionsNextPage,
        FootSessionsRole.exit => l10n.actionModeExit,
        FootSessionsRole.recordPlay => l10n.footCustomRecordPlay,
        FootSessionsRole.stop => l10n.actionStop,
        FootSessionsRole.open => '',
      },
      hold: pedal.role == FootSessionsRole.save && pedal.available
          ? l10n.actionNewLoop
          : null,
      // Rec/Play and Stop do what they do in Tracks: no cell.
      kind: switch (pedal.role) {
        FootSessionsRole.recordPlay ||
        FootSessionsRole.stop => FootPedalKind.same,
        _ => pedal.available ? FootPedalKind.lit : FootPedalKind.inert,
      },
      enabled: pedal.available,
    );
    return BlocProvider(
      create: (context) =>
          SessionPreviewCubit(context.read<SessionRepository>()),
      child: _SessionPreviewLoader(
        id: projection.previewId,
        child: FootStage(
          key: const Key('foot_sessions_view'),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: loopsHeight,
                child: FootColumns(
                  children: [
                    for (var slot = 0; slot < 4; slot++)
                      FootColumn(
                        key: ValueKey(bank * 4 + slot),
                        channel: bank * 4 + slot,
                        mode: InteractionMode.sessions,
                        body: FootMeter(channel: bank * 4 + slot),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              _SessionsHeading(projection: projection, setlist: setlist?.name),
              const SizedBox(height: 16),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  spacing: 16,
                  children: [
                    for (final button in PedalBindingKey.trackButtons)
                      Expanded(
                        child: _SessionCard(
                          pedal: projection[button],
                          setlist: setlist,
                          contacts: contacts,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          strip: FootStrip(
            mode: InteractionMode.sessions,
            contacts: contacts,
            pedals: {
              for (final button in const [
                PedalButton.recPlay,
                PedalButton.stop,
                PedalButton.undo,
                PedalButton.mode,
                PedalButton.clear,
                PedalButton.bank,
              ])
                button: strip(projection[button]),
            },
          ),
        ),
      ),
    );
  }
}

/// Asks the preview cubit for the session shown, and for none when there is
/// none or the face goes away. One place asks, so a session taking
/// another's place never has its read undone by the one that left.
class _SessionPreviewLoader extends StatefulWidget {
  const new({required this.id, required this.child});

  final String? id;
  final Widget child;

  @override
  State<_SessionPreviewLoader> createState() => _SessionPreviewLoaderState();
}

class _SessionPreviewLoaderState extends State<_SessionPreviewLoader> {
  /// The cubit, once a session has been asked for.
  SessionPreviewCubit? _cubit;

  void _show() {
    if (widget.id == null && _cubit == null) return;
    final cubit = _cubit ??= context.read<SessionPreviewCubit>();
    unawaited(cubit.show(widget.id));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_cubit == null) _show();
  }

  @override
  void didUpdateWidget(_SessionPreviewLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) _show();
  }

  @override
  void dispose() {
    unawaited(_cubit?.show(null));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The line that says what an Open would end, of a [song] or of a session, or
/// null when it ends nothing.
String? _interruptionLine(
  AppLocalizations l10n,
  FootSessionsInterruption interruption, {
  required bool song,
}) => switch (interruption) {
  FootSessionsInterruption.none => null,
  FootSessionsInterruption.playback =>
    song ? l10n.footSetlistStopsPlayback : l10n.footSessionsStopsPlayback,
  FootSessionsInterruption.take =>
    song ? l10n.footSetlistEndsTake : l10n.footSessionsEndsTake,
  FootSessionsInterruption.recording =>
    song ? l10n.footSetlistEndsRecording : l10n.footSessionsEndsRecording,
};

/// A session's setup in a few words, for the caption under its switch: the
/// looper mode and the tempo, or what it holds when the manifest names
/// neither.
String _setupWords(AppLocalizations l10n, FootSessionEntry session) {
  final mode = session.looperMode;
  final words = [
    if (mode != null) looperModeLabels(l10n)[mode]!.label,
    if (session.tempoBpm > 0)
      l10n.footSessionsTempo(tempoFigure(session.tempoBpm)),
  ];
  return words.isEmpty
      ? l10n.footSessionsTracks(session.trackCount)
      : words.join(' · ');
}

/// The line under the loops: `Sessions · page 1 of 3` and how the pedals
/// work, or why there is nothing to open. While a set is played, its name is
/// in the place of `Sessions`.
class _SessionsHeading extends StatelessWidget {
  const new({required this.projection, required this.setlist});

  final FootSessionsProjection projection;
  final String? setlist;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final none = projection.sessions.isEmpty;
    final open = projection.open;
    final notListed = setlist == null && open != null && !open.onFace
        ? open
        : null;
    final words = [
      if (!none && setlist != null)
        l10n.footSetlistHint
      else if (!none)
        l10n.footSessionsStageHint
      else if (projection.hiddenCount > 0)
        l10n.footSessionsAllHidden
      else
        l10n.footSessionsNone,
      if (notListed != null) l10n.footSessionsOpenNotListed(notListed.name),
    ].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: 16,
      children: [
        AppText(
          [
            setlist ?? l10n.actionModeSessions,
            if (!none)
              l10n.footSessionsPageLower(
                projection.page + 1,
                projection.pageCount,
              ),
          ].join(' · '),
          key: const Key('foot_sessions_page'),
          maxLines: 1,
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
        ),
        Expanded(
          child: FootSoft(
            words,
            key: Key(none ? 'foot_sessions_none' : 'foot_sessions_hint'),
            maxLines: 1,
          ),
        ),
      ],
    );
  }
}

/// A track pedal's session at the foot of its column: a stripe of the
/// pedal's colour, the name and its setup. The session shown opens up into
/// its details, what opening it ends, and the Hold's progress.
class _SessionCard extends StatelessWidget {
  const new({
    required this.pedal,
    required this.setlist,
    required this.contacts,
  });

  final FootSessionsPedal pedal;

  /// The set the session is a song of, or null while none is played.
  final FootSetlist? setlist;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final session = pedal.session;
    if (session == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final colour = footPedalColour(
      context,
      pedal.button,
      InteractionMode.sessions,
    );
    final recording = context.select<PerformanceRecorderCubit, bool>(
      (cubit) => cubit.state is PerformanceRecorderArmed,
    );
    final interruption = context.select<LooperBloc, FootSessionsInterruption>(
      (bloc) => footSessionsInterruption(bloc.state, recording: recording),
    );
    final (String sub, Color subColour) = pedal.opening
        ? (l10n.footSessionsOpening, context.stagePalette.ink)
        : pedal.current
        ? (l10n.footSessionsOpenNow, context.stagePalette.ink)
        : pedal.failed
        ? (l10n.footSessionsCouldNotOpen, context.stagePalette.dub)
        : pedal.previewed
        ? setlist?.songBy(1) == session.id
              ? (l10n.footSetlistNextShown, context.stagePalette.ink)
              : (l10n.footSessionsShown, context.stagePalette.dim)
        : setlist != null
        ? (
            session.tempoBpm > 0
                ? l10n.footSessionsTempo(tempoFigure(session.tempoBpm))
                : l10n.footSessionsNoTempo,
            context.stagePalette.dim,
          )
        : (_setupWords(l10n, session), context.stagePalette.dim);
    final name = setlist == null
        ? session.name
        : '${setlist!.numberOf(session.id)} · ${session.name}';
    final shown = pedal.previewed;
    // Only the session shown says what opening it ends and fills as it is
    // held; the others are their name and setup.
    final opens = shown && pedal.opens;
    final ends = opens
        ? _interruptionLine(l10n, interruption, song: setlist != null)
        : null;
    return FootPedalTarget(
      pedal: FootPedal(
        button: pedal.button,
        press: name,
        hold: pedal.opens ? l10n.footSessionsOpen : null,
        enabled: pedal.available,
      ),
      contacts: contacts,
      child: AnimatedContainer(
        key: Key('foot_sessions_card_${pedal.button.name}'),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
        decoration: BoxDecoration(
          color: context.stagePalette.column,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            width: 2,
            color: shown ? context.stagePalette.muted : Colors.transparent,
          ),
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 14,
            children: [
              SizedBox(
                width: 4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colour,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    AppText(
                      name,
                      key: shown
                          ? const Key('foot_sessions_preview_name')
                          : null,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 34,
                        height: 1.1,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.5,
                      ),
                    ),
                    FootSoft(sub, size: 20, colour: subColour, maxLines: 1),
                    if (shown)
                      _SessionDetails(session: session, setlist: setlist),
                    if (ends != null)
                      FootSoft(
                        ends,
                        key: const Key('foot_sessions_preview_ends'),
                        size: 20,
                        maxLines: 2,
                      ),
                    if (opens)
                      _HoldToOpen(button: pedal.button, colour: colour),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The shown session's setup, read from its file: loop mode, tempo, loop
/// length, tracks and effects; or a song's: its instruments, tempo, loop mode
/// and what it starts with.
class _SessionDetails extends StatelessWidget {
  const new({required this.session, required this.setlist});

  final FootSessionEntry session;
  final FootSetlist? setlist;

  static const int _effectNames = 4;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<SessionPreviewCubit>().state;
    final loaded = state.id == session.id;
    final preview = loaded ? state.preview : null;
    if (loaded && state.status == SessionPreviewStatus.unreadable) {
      return FootSoft(
        l10n.libraryPreviewUnreadable,
        key: const Key('foot_sessions_preview_unreadable'),
        size: 20,
        colour: context.stagePalette.dub,
        maxLines: 2,
      );
    }
    if (preview == null) return const SizedBox.shrink();
    final effects = {
      for (final effect in state.effects) fxBlockName(l10n, effect),
    }.toList();
    final mode = (
      l10n.loopTabMode,
      looperModeLabels(l10n)[preview.looperMode]!.label,
    );
    final tempo = (
      l10n.loopTempoSliderLabel,
      preview.summary.tempoBpm > 0
          ? '${l10n.footSessionsTempo(tempoFigure(preview.summary.tempoBpm))}'
                ' · ${preview.summary.tsNum}/${preview.summary.tsDen}'
          : l10n.footSessionsNoTempo,
    );
    final rows = <(String, String)>[
      if (setlist case final setlist?) ...[
        (
          l10n.setlistInstruments,
          session.instruments.isEmpty
              ? l10n.setlistNoInstruments
              : session.instruments.join(', '),
        ),
        tempo,
        mode,
        (
          l10n.setlistStartWith,
          setlist.savedLoops.contains(session.id)
              ? l10n.setlistSavedLoops
              : l10n.setlistEmptyTracks,
        ),
      ] else ...[
        mode,
        tempo,
        if (preview.loopBars > 0)
          (l10n.loopLengthLabel, l10n.stageBarsFigure(preview.loopBars))
        else if (preview.loopBeats > 0)
          (l10n.loopLengthLabel, l10n.stageBeatsFigure(preview.loopBeats)),
        (
          l10n.signalSectionTracks,
          l10n.footSessionsRecorded(
            {for (final track in preview.tracks) track.channel}.length,
          ),
        ),
        (
          l10n.fxTitle,
          effects.isEmpty
              ? l10n.footSessionsNoEffects
              : [
                  ...effects.take(_effectNames),
                  if (effects.length > _effectNames)
                    l10n.footSessionsMore(effects.length - _effectNames),
                ].join(', '),
        ),
      ],
    ];
    return Padding(
      key: const Key('foot_sessions_preview'),
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          for (final (index, (label, value)) in rows.indexed)
            Row(
              key: Key('foot_sessions_preview_row_$index'),
              spacing: 12,
              children: [
                AppText(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 20,
                    color: context.stagePalette.dim,
                  ),
                ),
                Expanded(child: _ReadoutValue(value)),
              ],
            ),
        ],
      ),
    );
  }
}

/// `Hold to open` and a bar in the pedal's colour that fills while the
/// pedal is held, over the hold time.
class _HoldToOpen extends StatelessWidget {
  const new({required this.button, required this.colour});

  final PedalButton button;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    final hold = context.select<ControlCubit, ({bool pending, Duration after})>(
      (cubit) => (
        pending: cubit.state.pendingHolds.contains(button),
        after: cubit.state.holdThreshold,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        FootSoft(context.l10n.footSessionsHoldToOpen, size: 18, maxLines: 1),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            height: 6,
            child: ColoredBox(
              color: context.stagePalette.segment,
              child: TweenAnimationBuilder<double>(
                key: Key('foot_sessions_hold_${button.name}_${hold.pending}'),
                tween: Tween(begin: 0, end: hold.pending ? 1 : 0),
                duration: hold.pending ? hold.after : Duration.zero,
                builder: (context, value, _) => FractionallySizedBox(
                  key: Key('foot_sessions_hold_fill_${button.name}'),
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: value,
                  child: ColoredBox(color: colour),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A value of the readout in words.
class _ReadoutValue extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    textAlign: TextAlign.end,
    style: const TextStyle(fontSize: 20),
  );
}
