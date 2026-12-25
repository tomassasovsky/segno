import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_saving.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/theme.dart';

/// What the band says left of the tempo (SEG-232): the bar's beats while a
/// count-in runs (`Tempo: counting in`), the REC timer while a performance
/// records and is saved (`Performance recording`), what is wrong with that
/// recording, and the backing pill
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
      StageRecWarnings(),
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
                        style: TextStyle(
                          color: context.stagePalette.muted,
                          fontFamily: SurfaceTheme.displayFont,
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
      color: lit ? context.stagePalette.ink : null,
      border: lit
          ? null
          : Border.all(color: context.stagePanelPalette.beatEdge, width: 2),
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

  /// Nothing: the full pill fades out and gives its room back.
  leaving,
}

/// The REC timer (`Performance recording: recording`): red, `REC` and the
/// time it has run; a tap stops it. Stopped, it reads `SAVING` while the
/// take is finished, then turns grey and fills as the mixdown and the
/// tracks are written (`Performance recording: saving`). Each change is one
/// control changing, with [StageMorph].
///
/// The saving faces run on their own clock (SEG-242): however short the
/// save, the pill fills smoothly, reads 100% only once the take is saved,
/// and stays full for [fullHold]. A new take, a discarded one or a failure
/// ends them at once. Nothing here delays the save.
class StageRecTimer extends StatefulWidget {
  /// Creates a [StageRecTimer].
  const new({this.short = false, super.key});

  /// Whether a message needs the room: while the take has a warning the pill
  /// leaves out `REC`, so the warning's mark takes little from the message.
  final bool short;

  /// The least time from the first `SAVING` to a full pill.
  static const Duration leastSaving = Duration(milliseconds: 1200);

  /// The least time `SAVING` shows the take's length before the pill turns
  /// grey, so one change ends before the next begins.
  static const Duration leastStopping = Duration(milliseconds: 320);

  /// How long the full pill stays before it fades.
  static const Duration fullHold = Duration(milliseconds: 250);

  /// `03:42`: minutes and seconds, the minutes going past 59.
  static String clock(Duration elapsed) {
    final minutes = elapsed.inMinutes.toString().padLeft(2, '0');
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  State<StageRecTimer> createState() => _StageRecTimerState();
}

class _StageRecTimerState extends State<StageRecTimer>
    with SingleTickerProviderStateMixin {
  /// The longest frame counted: after a stall the pill goes on from where
  /// it was instead of jumping.
  static const Duration _longestFrame = Duration(milliseconds: 100);

  /// The most shown before the take is saved: at the render's own 100% its
  /// DAW project is still to be written.
  static const int _mostUnsaved = 99;

  late final SavedNoticeHold _hold = context.read<SavedNoticeHold>();
  late final Ticker _ticker = createTicker(_onTick);
  Duration _lastTick = Duration.zero;

  /// How full the pill is drawn; the bar and the number both read it.
  final ValueNotifier<double> _shown = ValueNotifier(0);
  SavingFill _fill = SavingFill();

  _RecFace _face = _RecFace.off;
  int _seconds = 0;
  int _percent = 0;

  /// The take is being written, or is saved.
  bool _writing = false;
  bool _saved = false;

  /// Since the first `SAVING`, and since the pill was full.
  Duration _sinceSaving = Duration.zero;
  Duration _sinceFull = Duration.zero;

  bool _onScreen = true;
  bool _reduced = false;

  bool get _saving => switch (_face) {
    _RecFace.off || _RecFace.recording => false,
    _RecFace.stopping || _RecFace.saving || _RecFace.leaving => true,
  };

  @override
  void initState() {
    super.initState();
    final state = context.read<PerformanceRecorderCubit>().state;
    _take(state);
    if (state is PerformanceRecorderRendering && _saving) {
      // Built part way through a save: it goes on from there.
      _sinceSaving = StageRecTimer.leastSaving;
      _fill = SavingFill(_percent / 100);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onScreen = TickerMode.valuesOf(context).enabled;
    _reduced = MediaQuery.disableAnimationsOf(context);
    _advance(Duration.zero);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shown.dispose();
    _hold.setPill(shown: false);
    super.dispose();
  }

  void _onState(PerformanceRecorderState state) {
    final before = (_face, _seconds, _percent);
    _take(state);
    _advance(Duration.zero);
    if (before != (_face, _seconds, _percent)) setState(() {});
  }

  void _onTick(Duration elapsed) {
    final frame = elapsed - _lastTick;
    _lastTick = elapsed;
    final before = _face;
    _advance(frame < _longestFrame ? frame : _longestFrame);
    if (before != _face) setState(() {});
  }

  /// What [state] asks for.
  void _take(PerformanceRecorderState state) {
    switch (state) {
      case PerformanceRecorderArmed(:final elapsed):
        _face = _RecFace.recording;
        _seconds = elapsed.inSeconds;
      // A take an Open or a New session ended is not drawn over the new
      // session.
      case PerformanceRecorderFinalizing(
        :final elapsed,
        endedBySessionChange: false,
      ):
        if (!_saving) _start(_RecFace.stopping);
        _seconds = elapsed.inSeconds;
      case PerformanceRecorderRendering(
        :final percent,
        endedBySessionChange: false,
      ):
        if (!_saving) _start(_RecFace.saving);
        _writing = true;
        _percent = math.max(_percent, math.min(percent, _mostUnsaved));
      case PerformanceRecorderCompleted(
            discarded: false,
            endedBySessionChange: false,
          )
          when _saving:
        _writing = true;
        _saved = true;
        _percent = 100;
      default:
        _face = _RecFace.off;
    }
  }

  void _start(_RecFace face) {
    _face = face;
    _percent = 0;
    _writing = false;
    _saved = false;
    _sinceSaving = Duration.zero;
    _sinceFull = Duration.zero;
    _fill = SavingFill();
  }

  /// Moves the saving faces on by [frame], and keeps the ticker running
  /// only while there is more to move.
  void _advance(Duration frame) {
    if (_saving) {
      if (_onScreen) {
        _animate(frame);
      } else {
        // Behind another screen nothing moves: it is where it would end.
        _face = switch ((_saved, _writing)) {
          (true, _) => _RecFace.off,
          (_, true) => _RecFace.saving,
          _ => _face,
        };
        _sinceSaving = StageRecTimer.leastSaving;
        _fill = SavingFill(_percent / 100);
      }
    }
    // Once off, the pill fades out as it last was.
    if (_saving) _shown.value = _fill.shown;
    // The message takes the room the pill had, so it waits for that too:
    // beside the pill it would come up narrow, then jump.
    _hold.setPill(shown: _saving && _onScreen);
    final moving =
        _saving &&
        _onScreen &&
        (_saved ||
            _sinceSaving < StageRecTimer.leastSaving ||
            (_writing && _fill.shown < _percent / 100));
    if (moving && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    } else if (!moving && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _animate(Duration frame) {
    _sinceSaving += frame;
    if (_face == _RecFace.stopping) {
      if (!_writing || _sinceSaving < StageRecTimer.leastStopping) return;
      _face = _RecFace.saving;
      return;
    }
    if (_fill.shown == 1) {
      _sinceFull += frame;
      if (_sinceFull >= StageRecTimer.fullHold + StageMorph.duration) {
        _face = _RecFace.off;
      } else if (_sinceFull >= StageRecTimer.fullHold) {
        _face = _RecFace.leaving;
      }
      return;
    }
    final target = _percent / 100;
    if (!_reduced) {
      _fill.advance(
        frame.inMicroseconds / Duration.microsecondsPerSecond,
        target: target,
        finishing: _saved,
      );
    } else if (!_saved || _sinceSaving >= StageRecTimer.leastSaving) {
      _fill = SavingFill(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // `SAVING` shows the time the take ran, which the recorder keeps.
    final time = StageRecTimer.clock(Duration(seconds: _seconds));
    final warned = StageRecWarnings._of(context) != StageRecWarnings._none;
    return BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
      listener: (_, state) => _onState(state),
      child: StageMorph(
        gap: StageBandStatus.gap,
        child: switch (_face) {
          _RecFace.off || _RecFace.leaving => StageMorph.nothing,
          final face => _TimerPill(
            key: const ValueKey('timer'),
            face: face,
            short: widget.short && warned && face == _RecFace.recording,
            time: time,
            shown: _shown,
            semanticLabel: switch (face) {
              _RecFace.recording => l10n.a11yStageRecording(time),
              _RecFace.saving => l10n.a11yStageSavingPercent(_percent),
              _ => l10n.a11yStageSaving,
            },
            onTap: face == _RecFace.recording
                ? () => unawaited(
                    context.read<PerformanceRecorderCubit>().toggleArm(),
                  )
                : null,
          ),
        },
      ),
    );
  }
}

/// The filling pill's `64%`, at the right of the room `100%` takes, so the
/// pill keeps its size and the `%` stays still.
class _SavingPercent extends StatelessWidget {
  const new({required this.shown, required this.style});

  final ValueListenable<double> shown;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.centerRight,
    children: [
      // The figures are tabular: these are as wide as the widest number.
      Visibility(
        visible: false,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: AppText('000%', maxLines: 1, style: style),
      ),
      ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, shown, _) => AppText(
          '${(shown * 100).round()}%',
          key: const Key('stage_saving_percent'),
          maxLines: 1,
          style: style,
        ),
      ),
    ],
  );
}

/// The timer's `REC` or `SAVING`, on one centre line with its figures.
class _TimerWord extends StatelessWidget {
  const new(this.word, {required this.color});

  final String word;
  final Color color;

  /// The letter spacing, which also follows the last letter.
  static const double tracking = 1.6;

  @override
  Widget build(BuildContext context) => AppText(
    word,
    maxLines: 1,
    // Inter's capitals are centred on its ascent and descent. A line of
    // exactly the font's size keeps them there; its natural line rounds
    // both to whole pixels, which moves them up to 1 px, more or less by
    // the text size.
    textHeightBehavior: const TextHeightBehavior(
      leadingDistribution: TextLeadingDistribution.even,
    ),
    style: TextStyle(
      color: color,
      fontFamily: SurfaceTheme.displayFont,
      fontSize: 18,
      height: 1,
      leadingDistribution: TextLeadingDistribution.even,
      fontWeight: FontWeight.w700,
      letterSpacing: tracking,
    ),
  );
}

/// The timer: one pill whose edge and ground ease from red to grey, whose
/// fill grows as the take is written, and whose words change with
/// [StageMorph].
class _TimerPill extends StatelessWidget {
  const new({
    required this.face,
    required this.short,
    required this.time,
    required this.shown,
    required this.semanticLabel,
    required this.onTap,
    super.key,
  });

  final _RecFace face;

  /// Without its word: the dot and the time.
  final bool short;
  final String time;

  /// How full it is while it saves, `0..1`.
  final ValueListenable<double> shown;
  final String semanticLabel;
  final VoidCallback? onTap;

  static const double _edge = 2;

  /// From the pill's outer edge to its contents. A figure keeps about 1 px
  /// more clear at its right than a letter does at its left, so 1 less there
  /// leaves the same room to see at both ends.
  static const EdgeInsets _pad = EdgeInsets.only(left: 20, right: 19);

  static const double _gap = 12;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saving = face == _RecFace.saving;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final ease = reduced ? Duration.zero : StageMorph.duration;
    final figure = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: context.stagePalette.ink,
      fontSize: 30,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final contents = saving
        ? Row(
            key: const ValueKey('saving'),
            mainAxisSize: MainAxisSize.min,
            spacing: _gap - _TimerWord.tracking,
            children: [
              _TimerWord(
                l10n.stageSavingLabel,
                color: context.stagePalette.muted,
              ),
              _SavingPercent(shown: shown, style: figure),
            ],
          )
        : Row(
            key: ValueKey((face, short)),
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              SizedBox.square(
                dimension: 14,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.stagePalette.record,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              if (!short)
                _TimerWord(
                  face == _RecFace.recording
                      ? l10n.stageRecLabel
                      : l10n.stageSavingLabel,
                  color: context.stagePalette.record,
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
          color: saving
              ? Colors.transparent
              : context.stagePanelPalette.recTint,
          borderRadius: BorderRadius.circular(30),
          border: Border.all(
            color: saving
                ? context.stagePanelPalette.pillEdge
                : context.stagePalette.record,
            width: _edge,
          ),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Align(
                alignment: Alignment.centerLeft,
                child: AnimatedOpacity(
                  duration: ease,
                  curve: Curves.easeOut,
                  opacity: saving ? 1 : 0,
                  child: ValueListenableBuilder(
                    valueListenable: shown,
                    builder: (_, shown, child) => FractionallySizedBox(
                      widthFactor: shown,
                      heightFactor: 1,
                      child: child,
                    ),
                    child: ColoredBox(
                      color: context.stagePanelPalette.savingFill,
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: _pad - const EdgeInsets.symmetric(horizontal: _edge),
              child: Align(
                widthFactor: 1,
                // The figures are on the pill's centre line as they are; the
                // caps' nudge would put them under it.
                child: AppTextOptics(
                  opticalOffset: Offset.zero,
                  child: StageMorph(child: contents),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the running performance recording warns of, beside its timer
/// (SEG-145): `Low space` while its disk is nearly full, `Dropouts` once
/// audio was lost, one over the other when both hold. They go with the take.
///
/// [short], or with less room than the words need, they are one triangle, a
/// little larger than a message's own mark, with the band's gap on each side.
class StageRecWarnings extends StatelessWidget {
  /// Creates a [StageRecWarnings].
  const new({this.short = false, super.key});

  /// Whether the words give way.
  final bool short;

  /// The room the triangle alone takes, its gap included.
  static const double markRoom = _RecWarningMark._size + StageBandStatus.gap;

  static const ({bool dropouts, bool lowSpace}) _none = (
    lowSpace: false,
    dropouts: false,
  );

  /// What the running take warns of; [_none] with no take.
  static ({bool lowSpace, bool dropouts}) _of(BuildContext context) => context
      .select<PerformanceRecorderCubit, ({bool lowSpace, bool dropouts})>(
        (cubit) => switch (cubit.state) {
          PerformanceRecorderArmed(:final lowDiskWarning, :final overrun) => (
            lowSpace: lowDiskWarning,
            dropouts: overrun,
          ),
          _ => _none,
        },
      );

  @override
  Widget build(BuildContext context) {
    final (:lowSpace, :dropouts) = _of(context);
    final l10n = context.l10n;
    final words = [
      if (lowSpace) l10n.stageRecLowSpace,
      if (dropouts) l10n.stageRecDropouts,
    ];
    // The words are cut to their own box as they go, so they never cross the
    // timer.
    final style = _RecWarning._style(context);
    final wordsWidth = words.fold<double>(
      0,
      (width, word) => math.max(
        width,
        _RecWarning._mark +
            _RecWarning._spacing +
            noticeTextWidth(context, word, style).ceilToDouble() +
            StageBandStatus.gap,
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final short = this.short || box.maxWidth < wordsWidth;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            StageMorph(
              gap: StageBandStatus.gap,
              child: short && words.isNotEmpty
                  ? _RecWarningMark(
                      key: const ValueKey('stage_rec_warning_mark'),
                      label: words.join(', '),
                    )
                  : StageMorph.nothing,
            ),
            Flexible(
              child: ClipRect(
                child: StageMorph(
                  gap: StageBandStatus.gap,
                  child: short || words.isEmpty
                      ? StageMorph.nothing
                      : Column(
                          key: ValueKey((lowSpace, dropouts)),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 4,
                          children: [
                            if (lowSpace)
                              _RecWarning(
                                key: const Key('stage_rec_low_space'),
                                word: l10n.stageRecLowSpace,
                              ),
                            if (dropouts)
                              _RecWarning(
                                key: const Key('stage_rec_dropouts'),
                                word: l10n.stageRecDropouts,
                              ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The warnings with no room for their words: the triangle alone, large
/// enough to read from the stage.
class _RecWarningMark extends StatelessWidget {
  const new({required this.label, super.key});

  final String label;

  static const double _size = 36;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    label: label,
    child: StageGlyphView(
      glyph: StageGlyph.warn,
      color: context.stagePalette.amber,
      size: _size,
    ),
  );
}

/// One warning: the notices' warning triangle and its word, in amber.
class _RecWarning extends StatelessWidget {
  const new({required this.word, super.key});

  final String word;

  static const double _mark = 24;
  static const double _spacing = 10;

  static TextStyle _style(BuildContext context) => TextStyle(
    color: context.stagePalette.amber,
    fontFamily: SurfaceTheme.displayFont,
    fontSize: 22,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    label: word,
    child: ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: _spacing,
        children: [
          StageGlyphView(
            glyph: StageGlyph.warn,
            color: context.stagePalette.amber,
            size: _mark,
          ),
          AppText(word, maxLines: 1, style: _style(context)),
        ],
      ),
    ),
  );
}

/// A 60-high pill with a 2 px `#3A3A44` edge, filled from the left up to
/// [fraction].
class _FillPill extends StatelessWidget {
  const new({
    required this.fraction,
    required this.fill,
    required this.padding,
    required this.child,
    super.key,
  });

  static const double edge = 2;

  final double fraction;
  final Color fill;
  final double padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final at = fraction.clamp(0.0, 1.0);
    return Container(
      height: 60,
      padding: EdgeInsets.symmetric(horizontal: padding),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        border: Border.all(
          color: context.stagePanelPalette.pillEdge,
          width: edge,
        ),
        gradient: LinearGradient(
          colors: [fill, fill, Colors.transparent, Colors.transparent],
          stops: [0, at, at, 1],
        ),
      ),
      child: Align(widthFactor: 1, child: child),
    );
  }
}

/// The room the backing pill takes, its gap included: with its name in full,
/// with its name cut the shortest, with no name (`timed`), and as its play
/// mark alone.
typedef StageBackingRoom = ({
  double full,
  double named,
  double timed,
  double mark,
});

/// The loaded backing file as the band shows it.
typedef _Backing = ({String? name, bool playing, Duration at, Duration length});

/// `m:ss`, as the backing's times are written.
String backingTime(Duration d) =>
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

  /// The least its name is cut to, a letter or two and the ellipsis; with
  /// less room than that it is left out.
  static const double _leastName = 48;

  static const double _pad = 20;
  static const double _spacing = 14;
  static const double _glyph = 20;

  static TextStyle _nameStyle(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontFamily: SurfaceTheme.displayFont,
    fontSize: 24,
    fontWeight: FontWeight.w600,
  );

  static TextStyle _timeStyle(BuildContext context) => TextStyle(
    color: context.stagePalette.muted,
    fontFamily: SurfaceTheme.displayFont,
    fontSize: 22,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static _Backing _of(BuildContext context) =>
      context.select<BackingCubit, _Backing>((cubit) {
        final state = cubit.state.backing;
        return (
          name: state.loaded?.name,
          playing: state.player.playing,
          at: Duration(seconds: state.player.positionTime.inSeconds),
          length: Duration(seconds: state.player.length.inSeconds),
        );
      });

  static String _timeOf(_Backing backing) =>
      '${backingTime(backing.at)} / ${backingTime(backing.length)}';

  /// The room the pill takes; null with no file loaded.
  static StageBackingRoom? roomOf(BuildContext context) {
    final backing = _of(context);
    final name = backing.name;
    if (name == null) return null;
    final nameRoom = math.min(
      nameWidth,
      noticeTextWidth(context, name, _nameStyle(context)).ceilToDouble(),
    );
    const mark = 2 * (_pad + _FillPill.edge) + _glyph + StageBandStatus.gap;
    final timed =
        mark +
        _spacing +
        noticeTextWidth(
          context,
          _timeOf(backing),
          _timeStyle(context),
        ).ceilToDouble();
    return (
      full: timed + _spacing + nameRoom,
      named: timed + _spacing + math.min(nameRoom, _leastName),
      timed: timed,
      mark: mark,
    );
  }

  @override
  State<StageBackingPill> createState() => _StageBackingPillState();
}

class _StageBackingPillState extends State<StageBackingPill> {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final backing = StageBackingPill._of(context);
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
                backingTime(backing.at),
                backingTime(length),
              ),
              onTap: () => unawaited(openBackingPanel()),
              child: _FillPill(
                key: const Key('stage_backing_pill'),
                fraction: length > Duration.zero
                    ? backing.at.inMilliseconds / length.inMilliseconds
                    : 0,
                fill: context.stagePanelPalette.backingFill,
                padding: StageBackingPill._pad,
                child: _BackingContents(backing: backing, name: name),
              ),
            ),
    );
  }
}

/// The play mark, the name and the time. Short of room the name is cut and
/// then left out, and the time is drawn whole or not at all.
class _BackingContents extends StatelessWidget {
  const new({required this.backing, required this.name});

  final _Backing backing;
  final String name;

  @override
  Widget build(BuildContext context) {
    final time = StageBackingPill._timeOf(backing);
    final timed =
        StageBackingPill._glyph +
        StageBackingPill._spacing +
        noticeTextWidth(context, time, StageBackingPill._timeStyle(context));
    return LayoutBuilder(
      builder: (context, box) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: StageBackingPill._glyph,
            child: CustomPaint(
              painter: StageTransportGlyph(
                playing: backing.playing,
                stagePalette: context.stagePalette,
              ),
            ),
          ),
          if (box.maxWidth >= timed) ...[
            Flexible(
              child: Padding(
                padding: const EdgeInsets.only(left: StageBackingPill._spacing),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: StageBackingPill.nameWidth,
                  ),
                  child: AppText(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: StageBackingPill._nameStyle(context),
                  ),
                ),
              ),
            ),
            const SizedBox(width: StageBackingPill._spacing),
            AppText(
              time,
              maxLines: 1,
              softWrap: false,
              style: StageBackingPill._timeStyle(context),
            ),
          ],
        ],
      ),
    );
  }
}

/// The boards' play triangle (`M7 4v16l13-8z`, white) or stop square (a
/// 12 × 12 at (6, 6), radius 2, muted), in a 24-unit box.
class StageTransportGlyph extends CustomPainter {
  /// Creates a [StageTransportGlyph].
  const new({required this.playing, required this.stagePalette});

  final StagePalette stagePalette;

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
        Paint()..color = stagePalette.ink,
      );
    } else {
      canvas.drawRRect(
        RRect.fromLTRBR(6, 6, 18, 18, const Radius.circular(2)),
        Paint()..color = stagePalette.muted,
      );
    }
  }

  @override
  bool shouldRepaint(StageTransportGlyph old) =>
      old.playing != playing || old.stagePalette != stagePalette;
}
