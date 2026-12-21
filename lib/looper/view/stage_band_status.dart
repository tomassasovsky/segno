import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/theme.dart';

/// What the band says left of the tempo (SEG-232): the bar's beats while a
/// count-in runs (`Tempo: counting in`), the REC timer while a performance
/// records and is saved (`Performance recording`), and the backing pill
/// while a backing file is loaded (`Backing: playing on the stage`). Each
/// comes and goes with [StageMorph]; with none of them the band has
/// nothing here.
class StageBandStatus extends StatelessWidget {
  /// Creates a [StageBandStatus].
  const new({super.key});

  /// The gap between each and the next, and before the tempo.
  static const double gap = 24;

  @override
  Widget build(BuildContext context) => const Row(
    mainAxisSize: MainAxisSize.min,
    // Short of room the backing pill gives way: its name is cut short.
    children: [
      StageCountInBeats(),
      StageRecTimer(),
      Flexible(child: StageBackingPill()),
    ],
  );
}

/// How far into the bar a count-in is, and how long the bar is.
typedef _Beats = ({int beatsLeft, int perBar});

/// `COUNT-IN` and the bar's beats as dots, the one sounding white
/// (`Tempo: counting in`).
class StageCountInBeats extends StatelessWidget {
  /// Creates a [StageCountInBeats].
  const new({super.key});

  /// Which of [perBar] dots is lit with [beatsLeft] beats to go: the count
  /// ends on the bar's last beat, so the first beat of the count is the
  /// bar's first.
  static int litBeat(int beatsLeft, int perBar) =>
      (perBar - beatsLeft % perBar) % perBar;

  @override
  Widget build(BuildContext context) {
    final beats = context.select<LooperBloc, _Beats>((bloc) {
      final transport = bloc.state.transport;
      return (
        beatsLeft: transport.countingIn ? transport.countInBeatsLeft : 0,
        perBar: transport.tsNum,
      );
    });
    final counting = beats.beatsLeft > 0 && beats.perBar > 0;
    return StageMorph(
      gap: StageBandStatus.gap,
      child: !counting
          ? StageMorph.nothing
          : Semantics(
              key: const ValueKey('count_in'),
              liveRegion: true,
              label: context.l10n.countingInLabel(beats.beatsLeft),
              child: ExcludeSemantics(
                child: SizedBox(
                  key: const Key('stage_count_in'),
                  height: 60,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 14,
                    children: [
                      AppText(
                        context.l10n.loopTempoCountIn.toUpperCase(),
                        maxLines: 1,
                        style: const TextStyle(
                          color: StagePalette.muted,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.6,
                        ),
                      ),
                      for (var beat = 0; beat < beats.perBar; beat++)
                        _Beat(
                          lit: beat == litBeat(beats.beatsLeft, beats.perBar),
                        ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// A beat: a white dot when it sounds, a ring before.
class _Beat extends StatelessWidget {
  const new({required this.lit});

  final bool lit;

  @override
  Widget build(BuildContext context) => Container(
    width: 22,
    height: 22,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: lit ? StagePalette.ink : null,
      border: lit
          ? null
          : Border.all(color: StagePanelPalette.beatEdge, width: 2),
    ),
  );
}

/// What the REC timer shows.
enum _RecFace {
  /// Nothing: no take records or is being saved.
  off,

  /// `REC` and the time.
  recording,

  /// `SAVING` and the time, while the take is finished.
  stopping,

  /// The grey pill, filling.
  saving,
}

/// The performance recorder as the band shows it; a record, so a tick that
/// changes no whole second rebuilds nothing.
typedef _Rec = ({_RecFace face, int seconds, int percent});

_Rec _recOf(PerformanceRecorderState state) => switch (state) {
  PerformanceRecorderArmed(:final elapsed) => (
    face: _RecFace.recording,
    seconds: elapsed.inSeconds,
    percent: 0,
  ),
  // A take an Open or a New session ended is not drawn over the new
  // session.
  PerformanceRecorderFinalizing(:final elapsed, :final endedBySessionChange)
      when !endedBySessionChange =>
    (face: _RecFace.stopping, seconds: elapsed.inSeconds, percent: 0),
  PerformanceRecorderRendering(:final endedBySessionChange, :final percent)
      when !endedBySessionChange =>
    (face: _RecFace.saving, seconds: 0, percent: percent),
  _ => (face: _RecFace.off, seconds: 0, percent: 0),
};

/// The REC timer (`Performance recording: recording`): red, `REC` and the
/// time it has run; a tap stops it. Stopped, it reads `SAVING` while the
/// take is finished, then turns grey and fills as the mixdown and the
/// tracks are written (`Performance recording: saving`). Each change is one
/// control changing, with [StageMorph].
class StageRecTimer extends StatelessWidget {
  /// Creates a [StageRecTimer].
  const new({super.key});

  /// `03:42`: minutes and seconds, the minutes going past 59.
  static String clock(Duration elapsed) {
    final minutes = elapsed.inMinutes.toString().padLeft(2, '0');
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rec = context.select<PerformanceRecorderCubit, _Rec>(
      (cubit) => _recOf(cubit.state),
    );
    // `SAVING` shows the time the take ran, which the recorder keeps.
    final time = StageRecTimer.clock(Duration(seconds: rec.seconds));
    return StageMorph(
      gap: StageBandStatus.gap,
      child: switch (rec.face) {
        _RecFace.off => StageMorph.nothing,
        final face => _TimerPill(
          key: const ValueKey('timer'),
          face: face,
          time: time,
          percent: rec.percent,
          semanticLabel: switch (face) {
            _RecFace.recording => l10n.a11yStageRecording(time),
            _RecFace.saving => l10n.a11yStageSavingPercent(rec.percent),
            _ => l10n.a11yStageSaving,
          },
          onTap: face == _RecFace.recording
              ? () => unawaited(
                  context.read<PerformanceRecorderCubit>().toggleArm(),
                )
              : null,
        ),
      },
    );
  }
}

/// The timer: one pill whose edge and ground ease from red to grey, whose
/// fill grows as the take is written, and whose words change with
/// [StageMorph].
class _TimerPill extends StatelessWidget {
  const new({
    required this.face,
    required this.time,
    required this.percent,
    required this.semanticLabel,
    required this.onTap,
    super.key,
  });

  final _RecFace face;
  final String time;
  final int percent;
  final String semanticLabel;
  final VoidCallback? onTap;

  /// The grey pill's width on the board.
  static const double savingWidth = 230;

  static const double _pad = 20;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saving = face == _RecFace.saving;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final ease = reduced ? Duration.zero : StageMorph.duration;
    const word = TextStyle(
      fontSize: 18,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.6,
    );
    const figure = TextStyle(
      color: StagePalette.ink,
      fontSize: 30,
      fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final contents = saving
        ? ConstrainedBox(
            key: const ValueKey('saving'),
            // The board's 230, wider where the words need it (`GUARDANDO`).
            constraints: const BoxConstraints(
              minWidth: savingWidth - 2 * _pad - 4,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 12,
              children: [
                AppText(
                  l10n.stageSavingLabel,
                  maxLines: 1,
                  style: word.copyWith(color: StagePalette.muted),
                ),
                AppText('$percent%', maxLines: 1, style: figure),
              ],
            ),
          )
        : Row(
            key: ValueKey(face),
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              const SizedBox.square(
                dimension: 14,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: StagePalette.record,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              AppText(
                face == _RecFace.recording
                    ? l10n.stageRecLabel
                    : l10n.stageSavingLabel,
                maxLines: 1,
                style: word.copyWith(color: StagePalette.record),
              ),
              AppText(
                time,
                key: const Key('stage_rec_time'),
                maxLines: 1,
                style: figure,
              ),
            ],
          );
    return StagePanelTap(
      key: const Key('stage_rec_timer'),
      radius: 30,
      semanticLabel: semanticLabel,
      onTap: onTap,
      child: AnimatedContainer(
        duration: ease,
        curve: Curves.easeOut,
        height: 60,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: saving ? Colors.transparent : StagePanelPalette.recTint,
          borderRadius: BorderRadius.circular(30),
          border: Border.all(
            color: saving ? StagePanelPalette.pillEdge : StagePalette.record,
            width: 2,
          ),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Align(
                alignment: Alignment.centerLeft,
                child: AnimatedFractionallySizedBox(
                  duration: ease,
                  curve: Curves.easeOut,
                  widthFactor: saving ? percent / 100 : 0,
                  heightFactor: 1,
                  child: const ColoredBox(color: StagePanelPalette.savingFill),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: _pad),
              child: Align(widthFactor: 1, child: StageMorph(child: contents)),
            ),
          ],
        ),
      ),
    );
  }
}

/// A 60-high pill with a 2 px `#3A3A44` edge, filled from the left up to
/// [fraction].
class _FillPill extends StatelessWidget {
  const new({
    required this.fraction,
    required this.fill,
    required this.padding,
    required this.spacing,
    required this.children,
    super.key,
  });

  final double fraction;
  final Color fill;
  final double padding;
  final double spacing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final at = fraction.clamp(0.0, 1.0);
    return Container(
      height: 60,
      padding: EdgeInsets.symmetric(horizontal: padding),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: StagePanelPalette.pillEdge, width: 2),
        gradient: LinearGradient(
          colors: [fill, fill, Colors.transparent, Colors.transparent],
          stops: [0, at, at, 1],
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: spacing,
        children: children,
      ),
    );
  }
}

/// The loaded backing file as the band shows it.
typedef _Backing = ({String? name, bool playing, Duration at, Duration length});

/// `m:ss`.
String _time(Duration d) =>
    '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

/// The backing pill (`Backing: playing on the stage`): play or stopped, the
/// file's name, and how far it has played, filling as it plays. A tap opens
/// the backing panel under it. With no file loaded it is not there.
class StageBackingPill extends StatefulWidget {
  /// Creates a [StageBackingPill].
  const new({super.key});

  /// The widest the file's name is drawn; a longer one, or one the band
  /// has no room for, is cut short with an ellipsis.
  static const double nameWidth = 360;

  @override
  State<StageBackingPill> createState() => _StageBackingPillState();
}

class _StageBackingPillState extends State<StageBackingPill> {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final backing = context.select<BackingCubit, _Backing>((cubit) {
      final state = cubit.state.backing;
      return (
        name: state.loaded?.name,
        playing: state.player.playing,
        at: Duration(seconds: state.player.positionTime.inSeconds),
        length: Duration(seconds: state.player.length.inSeconds),
      );
    });
    final name = backing.name;
    final length = backing.length;
    return StageMorph(
      gap: StageBandStatus.gap,
      child: name == null
          ? StageMorph.nothing
          : StagePanelTap(
              key: const ValueKey('backing'),
              radius: 30,
              semanticLabel: l10n.a11yStageBacking(
                name,
                _time(backing.at),
                _time(length),
              ),
              onTap: () => unawaited(openBackingPanel()),
              child: _FillPill(
                key: const Key('stage_backing_pill'),
                fraction: length > Duration.zero
                    ? backing.at.inMilliseconds / length.inMilliseconds
                    : 0,
                fill: StagePanelPalette.backingFill,
                padding: 20,
                spacing: 14,
                children: [
                  SizedBox.square(
                    dimension: 20,
                    child: CustomPaint(
                      painter: StageTransportGlyph(playing: backing.playing),
                    ),
                  ),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: StageBackingPill.nameWidth,
                      ),
                      child: AppText(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: StagePalette.ink,
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  Flexible(
                    child: AppText(
                      '${_time(backing.at)} / ${_time(length)}',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: StagePalette.muted,
                        fontSize: 22,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// The boards' play triangle (`M7 4v16l13-8z`, white) or stop square (a
/// 12 × 12 at (6, 6), radius 2, muted), in a 24-unit box.
class StageTransportGlyph extends CustomPainter {
  /// Creates a [StageTransportGlyph].
  const new({required this.playing});

  /// The triangle; else the square.
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    if (playing) {
      canvas.drawPath(
        Path()
          ..moveTo(7, 4)
          ..lineTo(7, 20)
          ..lineTo(20, 12)
          ..close(),
        Paint()..color = StagePalette.ink,
      );
    } else {
      canvas.drawRRect(
        RRect.fromLTRBR(6, 6, 18, 18, const Radius.circular(2)),
        Paint()..color = StagePalette.muted,
      );
    }
  }

  @override
  bool shouldRepaint(StageTransportGlyph old) => old.playing != playing;
}
