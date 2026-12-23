import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/view/standing_notices.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/monitor_through_status.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Where the pad of Monitor through track stands, which its menu opens
/// beside.
const Rect boardThroughPad = Rect.fromLTWH(1556, 648, 332, 212);

/// What a [MonitorThrough] is called.
String monitorThroughLabel(AppLocalizations l10n, MonitorThrough mode) =>
    switch (mode) {
      MonitorThrough.off => l10n.monitorThroughOff,
      MonitorThrough.armed => l10n.monitorThroughArmed,
      MonitorThrough.recording => l10n.monitorThroughRecording,
    };

/// When the effects of track [channel] are heard on its inputs. Watched.
MonitorThrough watchMonitorThrough(BuildContext context, int channel) =>
    context.select<LooperBloc, MonitorThrough>(
      (b) =>
          b.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.monitorThrough ??
          MonitorThrough.off,
    );

/// What Monitor through track does on track [channel] now. Watched.
MonitorThroughStatus watchMonitorThroughStatus(
  BuildContext context,
  int channel,
) {
  final monitors = context.select<MonitorCubit, MonitorState>((c) => c.state);
  return context.select<LooperBloc, MonitorThroughStatus>(
    (b) =>
        MonitorThroughStatus.of(b.state, channel, monitorOf: monitors.forInput),
  );
}

/// The names of [inputs] as one list, each stereo pair once. Watched.
String _watchNames(BuildContext context, List<int> inputs) {
  final shown = context.select<LooperBloc, List<int>>(
    (b) =>
        {for (final input in inputs) soundInputShown(b.state, input)}.toList(),
  );
  return fxHeldList(context.l10n, [
    for (final input in shown) watchInputName(context, input),
  ]);
}

String _watchWords(BuildContext context, MonitorThroughStatus status) {
  final l10n = context.l10n;
  final number = (status.track ?? 0) + 1;
  return switch (status.state) {
    MonitorThroughState.off => l10n.monitorThroughIsOff,
    MonitorThroughState.active => l10n.monitorThroughActive,
    MonitorThroughState.activeStopped => l10n.monitorThroughActiveStopped,
    MonitorThroughState.untilRecording => l10n.monitorThroughUntilRecording,
    MonitorThroughState.untilSelected => l10n.monitorThroughUntilSelected,
    MonitorThroughState.otherTrack => l10n.monitorThroughOther(number),
    MonitorThroughState.otherRecords => l10n.monitorThroughOtherRecords(number),
    MonitorThroughState.noRoom => l10n.monitorThroughHeld,
    MonitorThroughState.noEffects => l10n.monitorThroughNoEffects,
    MonitorThroughState.effectsOff => l10n.monitorThroughEffectsOff,
    MonitorThroughState.noInput => l10n.monitorThroughNoInput,
    MonitorThroughState.muted => l10n.monitorThroughMuted,
    MonitorThroughState.soloedAway => l10n.monitorThroughSoloed,
    MonitorThroughState.fadedOut => l10n.monitorThroughFaded,
    MonitorThroughState.noOutput => l10n.monitorThroughNoOutput,
    MonitorThroughState.neverHeard => l10n.monitorThroughNever(
      _watchNames(context, status.inputs),
    ),
    MonitorThroughState.inputMuted => l10n.monitorThroughInputMuted(
      _watchNames(context, status.inputs),
    ),
    MonitorThroughState.needsAlways => l10n.monitorThroughNeedsAlways,
  };
}

/// Monitor through track on a track's board: its choice, and what it does
/// now. It opens the menu that changes it.
class BoardThroughPad extends StatelessWidget {
  /// Creates a [BoardThroughPad] for track [channel].
  const new({
    required this.channel,
    required this.refused,
    required this.onTap,
    super.key,
  });

  /// The track.
  final int channel;

  /// Whether the last choice was refused for lack of room.
  final bool refused;

  /// Opens the menu.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.soundBoardPalette;
    final mode = watchMonitorThrough(context, channel);
    final status = watchMonitorThroughStatus(context, channel);
    final words = refused
        ? l10n.monitorThroughRefused
        : _watchWords(context, status);
    final on = mode != MonitorThrough.off;
    final choice = monitorThroughLabel(l10n, mode);
    return Positioned.fromRect(
      rect: boardThroughPad,
      child: BoardTap(
        key: const Key('board_through'),
        semanticLabel: '${l10n.monitorThrough}, $choice. $words',
        borderRadius: 26,
        color: palette.pad,
        pressedColor: palette.cardPressed,
        back: Duration.zero,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: palette.outline, width: 2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 30,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AppText(
                    l10n.monitorThrough,
                    style: TextStyle(
                      color: palette.muted,
                      fontSize: 24,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              AnimatedContainer(
                duration: boardBack,
                curve: boardEase,
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: on ? palette.ink : palette.padKey,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: BoardTint(
                  color: on ? palette.onInk : palette.ink,
                  builder: (context, color) => FittedBox(
                    fit: BoxFit.scaleDown,
                    child: AppText(
                      choice,
                      style: TextStyle(
                        color: color,
                        fontSize: 26,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Center(
                  child: _StatusWords(
                    words,
                    warning:
                        refused || status.state == MonitorThroughState.noRoom,
                    strong: status.isActive,
                    size: 21,
                    align: TextAlign.center,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the setting does now, in up to three lines.
class _StatusWords extends StatelessWidget {
  const new(
    this.words, {
    required this.warning,
    required this.strong,
    required this.size,
    this.align = TextAlign.start,
  });

  final String words;
  final bool warning;
  final bool strong;
  final double size;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    final palette = context.soundBoardPalette;
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 300),
      reverseDuration: Duration.zero,
      switchInCurve: boardEase,
      child: AppText(
        key: ValueKey(words),
        words,
        maxLines: 3,
        textAlign: align,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: warning
              ? palette.warning
              : strong
              ? palette.ink
              : palette.muted,
          fontSize: size,
          height: 1.2,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

/// The menu of Monitor through track: its choices, and under them what the
/// one chosen does now. It keeps one size whatever it says.
class BoardThroughMenu extends StatelessWidget {
  /// Creates a [BoardThroughMenu] for track [channel].
  const new({required this.channel, required this.edits, super.key});

  /// The track.
  final int channel;

  /// What it changes.
  final BoardEdits edits;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = watchMonitorThrough(context, channel);
    final status = watchMonitorThroughStatus(context, channel);
    final refused = edits.throughRefused == channel;
    final notes = [
      if (status.never.isNotEmpty)
        l10n.monitorThroughSomeNever(_watchNames(context, status.never)),
      if (status.delayMs >= MonitorThroughStatus.noticedDelayMs)
        l10n.monitorThroughDelay(status.delayMs),
      l10n.monitorThroughClean,
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BoardPopoverTitle(l10n.monitorThrough),
        BoardPicks<MonitorThrough>(
          choices: [
            for (final each in MonitorThrough.values)
              (value: each, label: monitorThroughLabel(l10n, each), flex: 1),
          ],
          chosen: mode,
          onPick: (mode) => edits.setMonitorThrough(channel, mode),
        ),
        SizedBox(
          height: 224,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  liveRegion: true,
                  child: _StatusWords(
                    refused
                        ? l10n.monitorThroughRefused
                        : _watchWords(context, status),
                    warning:
                        refused || status.state == MonitorThroughState.noRoom,
                    strong: true,
                    size: 24,
                  ),
                ),
                const Spacer(),
                for (final note in notes)
                  SizedBox(
                    height: 30,
                    child: FitText(
                      note,
                      style: TextStyle(
                        color: context.soundBoardPalette.muted,
                        fontSize: 21,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
