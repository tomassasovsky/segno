import 'dart:math' as math;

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
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Where the line of Monitor through track can stand, under the outputs: up to
/// the right edge of the tiles along the bottom. Its menu opens beside it.
const Rect boardThroughPlace = Rect.fromLTRB(1536, 632, 1872, 696);

/// The width of the menu of Monitor through track: each choice has room for
/// its words on one line.
const double boardThroughMenuWidth = 732;

/// What a [MonitorThrough] is called.
String monitorThroughLabel(AppLocalizations l10n, MonitorThrough mode) =>
    switch (mode) {
      MonitorThrough.off => l10n.monitorThroughOff,
      MonitorThrough.selected => l10n.monitorThroughSelected,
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

/// What the setting does now, in one sentence. While it is heard, an input
/// left out or a delay the player can feel is worth more than saying so.
String _watchWords(BuildContext context, MonitorThroughStatus status) {
  final l10n = context.l10n;
  if (status.isActive && status.never.isNotEmpty) {
    return l10n.monitorThroughSomeNever(_watchNames(context, status.never));
  }
  if (status.isActive &&
      status.delayMs >= MonitorThroughStatus.noticedDelayMs) {
    return l10n.monitorThroughDelay(status.delayMs);
  }
  final number = (status.track ?? 0) + 1;
  return switch (status.state) {
    MonitorThroughState.off => l10n.monitorThroughIsOff,
    MonitorThroughState.active => l10n.monitorThroughActive,
    MonitorThroughState.activeStopped => l10n.monitorThroughActiveStopped,
    MonitorThroughState.untilRecording => l10n.monitorThroughUntilRecording,
    MonitorThroughState.untilSelected => l10n.monitorThroughUntilSelected,
    MonitorThroughState.untilArmed => l10n.monitorThroughUntilArmed,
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

/// Monitor through track on a track's board: a quiet line with its choice,
/// marked while the choice does nothing or was refused. It opens the menu that
/// says why and changes it.
class BoardThroughLine extends StatelessWidget {
  /// Creates a [BoardThroughLine] for track [channel].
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
    final choice = monitorThroughLabel(l10n, mode);
    final marked = refused || status.doesNothing;
    return Positioned.fromRect(
      rect: boardThroughPlace.inflate(_LinePlace.beside),
      child: CustomSingleChildLayout(
        delegate: const _LinePlace(),
        child: BoardTap(
          key: const Key('board_through'),
          semanticLabel: '${l10n.monitorThrough}, $choice. $words',
          borderRadius: 32,
          pressedColor: palette.pressedSoft,
          back: Duration.zero,
          onTap: onTap,
          child: Container(
            height: boardThroughPlace.height,
            padding: const EdgeInsets.symmetric(horizontal: _LinePlace.beside),
            child: Center(
              widthFactor: 1,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: BoardTint(
                  color: marked
                      ? palette.warning
                      : mode == MonitorThrough.off
                      ? palette.muted
                      : palette.ink,
                  builder: (context, color) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppText(
                        l10n.monitorThroughShort,
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: 22,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 10),
                      if (marked) ...[
                        BoardGlyphView(
                          key: const Key('board_through_mark'),
                          glyph: BoardGlyph.attention,
                          color: color,
                          size: 24,
                        ),
                        const SizedBox(width: 6),
                      ],
                      AppText(
                        choice,
                        style: TextStyle(
                          color: color,
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Stands the line under the middle of the speaker, or as near it as the words
/// stay inside [boardThroughPlace].
class _LinePlace extends SingleChildLayoutDelegate {
  const new();

  /// The room beside the words that lights with a finger on them.
  static const double beside = 8;

  static const double _middle = 1722;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    math.min(
      _middle - boardThroughPlace.left + beside - childSize.width / 2,
      size.width - childSize.width,
    ),
    (size.height - childSize.height) / 2,
  );

  @override
  bool shouldRelayout(_LinePlace oldDelegate) => false;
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
    final palette = context.soundBoardPalette;
    final mode = watchMonitorThrough(context, channel);
    final status = watchMonitorThroughStatus(context, channel);
    final refused = edits.throughRefused == channel;
    final words = refused
        ? l10n.monitorThroughRefused
        : _watchWords(context, status);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BoardPopoverTitle(l10n.monitorThrough),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: BoardPicks<MonitorThrough>(
            choices: [
              for (final each in MonitorThrough.values)
                (value: each, label: monitorThroughLabel(l10n, each), flex: 1),
            ],
            chosen: mode,
            onPick: (mode) => edits.setMonitorThrough(channel, mode),
          ),
        ),
        Container(
          height: 61,
          // Room for one line at its own size, or two at the smallest.
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 8),
          alignment: Alignment.centerLeft,
          child: Semantics(
            liveRegion: true,
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 300),
              reverseDuration: Duration.zero,
              switchInCurve: boardEase,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.centerLeft,
                children: [...previous, ?current],
              ),
              child: FitText(
                key: ValueKey(words),
                words,
                lines: 2,
                style: TextStyle(
                  color: refused || status.doesNothing
                      ? palette.warning
                      : palette.ink,
                  fontSize: 24,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
