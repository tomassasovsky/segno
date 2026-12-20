import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/model/foot_speed.dart' show speedFactorLabel;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/output_level_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/transport_clock_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/slot_row.dart';
import 'package:segno/looper/view/stage_tempo_panel.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/theme/theme.dart';

/// The session strip under the track run (the accepted stage): tempo and time
/// signature with the count-in and click beside them, the elapsed transport
/// time, the output level with its clip warning, and the loop mode. Each
/// readout is subscribed to its own slice so a level tick redraws one figure
/// and a beat nothing at all. The tempo opens the tempo panel above the strip
/// (SEG-194) and the loop mode opens Loop settings on its Loop mode tab
/// (#1653, #1659).
class StageFooter extends StatelessWidget {
  /// Creates a [StageFooter].
  const new({super.key});

  /// The narrowest strip the four slots are laid out at; a narrower window
  /// scales the strip down as one piece.
  static const double minWidth = 900;

  /// The strip's height, and so the height of its touch targets.
  static const double height = 44;

  @override
  Widget build(BuildContext context) => Padding(
    // The pen's 22 above the readouts, and the stage's one side inset, the
    // top bar's, so both bars of the stage end at the same edges (#1590
    // STG-1).
    padding: const EdgeInsets.fromLTRB(
      StageTopBar.sideInset,
      22,
      StageTopBar.sideInset,
      0,
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: height),
      // Four fixed slots across the strip (#1308): a readout changing value
      // or length moves neither itself nor its neighbours. The tempo's slot
      // is two of the five shares, for the count-in and click beside it
      // (SEG-194), which puts the clock on the stage's centre line. Scaled
      // down as one strip in a window narrower than [minWidth].
      child: const SlotRow(
        key: Key('stage_footer'),
        minWidth: minWidth,
        slots: [
          RowSlot(flex: 2, child: _TempoBlock()),
          RowSlot(alignment: Alignment.center, child: _ElapsedClock()),
          RowSlot(alignment: Alignment.center, child: _OutputLevel()),
          RowSlot(
            alignment: AlignmentDirectional.centerEnd,
            // The loop mode keeps the slot's end; the speed marker, when
            // there is one, stands before it, and the pair scales down
            // rather than overflow a narrow slot.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerEnd,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [_LoopSpeedMarker(), _LoopModePill()],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// The tempo slice the strip renders. A record, so `context.select` compares
/// it structurally and a per-poll engine tick rebuilds nothing until a drawn
/// fact changes.
typedef _TempoFacts = ({double bpm, bool hasTempo, int tsNum, int tsDen});

/// The count-in and click the strip names beside the tempo; null until the
/// setting has loaded.
typedef _SetupFacts = ({int? countInBars, ClickMode? click});

/// `84.0 BPM  4/4  ·  Count-in 1 bar  ·  Click: Recording`. The bpm figure
/// reads `—` on the tempo-free path (`TempoSource.none`): drawing `0.0` over
/// a grid that does not exist would state a wrong fact. A tap opens the tempo
/// panel above the strip (SEG-194), which sets all three.
class _TempoBlock extends StatefulWidget {
  const new();

  /// The bpm figure's box: five tabular Inter figures at 32.
  static const double bpmWidth = 96;

  @override
  State<_TempoBlock> createState() => _TempoBlockState();
}

class _TempoBlockState extends State<_TempoBlock> {
  final OverlayPortalController _panel = OverlayPortalController();

  void _openAllSettings() {
    _panel.hide();
    unawaited(openLoopSettings(initial: LoopSettingsTab.tempo));
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final tempo = context.select<LooperBloc, _TempoFacts>((bloc) {
      final transport = bloc.state.transport;
      return (
        bpm: transport.tempoBpm,
        hasTempo: transport.tempoSource != TempoSource.none,
        tsNum: transport.tsNum,
        tsDen: transport.tsDen,
      );
    });
    final setup = context.select<TempoCubit, _SetupFacts>(
      (cubit) => (
        countInBars: cubit.state.confirmedRecordStart?.countInBars,
        click: cubit.state.confirmedClickMode,
      ),
    );
    final bpm = tempo.hasTempo ? tempo.bpm.toStringAsFixed(1) : '—';
    final signature = '${tempo.tsNum}/${tempo.tsDen}';
    final setupParts = [
      if (setup.countInBars case final bars?)
        if (bars == 0)
          l10n.stageFooterCountInOff
        else
          l10n.stageFooterCountInBars(bars),
      if (setup.click case final click?)
        l10n.stageFooterClick(hearClickLabel(l10n, click)),
    ];
    final secondary = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: surface.textSecondary,
      fontSize: 24,
      height: 1,
    );
    return OverlayPortal(
      controller: _panel,
      overlayChildBuilder: (_) => StageTempoPanelLayer(
        onClose: _panel.hide,
        onAllSettings: _openAllSettings,
      ),
      child: _FooterTarget(
        semanticLabel: [
          l10n.a11yStageTempo(bpm, signature),
          ...setupParts,
        ].join(', '),
        onTap: _panel.show,
        child: Row(
          key: const Key('stage_footer_tempo'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            // A fixed box for the figure, sized for `999.9`: `—`, `84.0`
            // and `120.0` all leave BPM and the signature where they are.
            SizedBox(
              width: _TempoBlock.bpmWidth,
              child: AppText(
                bpm,
                key: const Key('stage_footer_bpm'),
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: SurfaceTheme.displayFont,
                  color: surface.textPrimary,
                  fontSize: 32,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1,
                ),
              ),
            ),
            const SizedBox(width: 6),
            AppText(l10n.stageBpmUnit, style: secondary),
            const SizedBox(width: 22),
            AppText(
              signature,
              key: const Key('stage_footer_signature'),
              maxLines: 1,
              style: secondary,
            ),
            // The count-in and click the next take starts with, at 20 so
            // the longest pair in Spanish shows in full on the console's
            // screen. In a narrower window what does not fit its slot is
            // shortened here, not the tempo.
            if (setupParts.isNotEmpty)
              Flexible(
                child: AppText(
                  [for (final part in setupParts) '  ·  $part'].join(),
                  key: const Key('stage_footer_setup'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: secondary.copyWith(fontSize: 20),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// `00:01:23` — [TransportClockCubit]'s elapsed transport time: wall time
/// while anything records or plays, holding across a stop and resetting only
/// when the rig empties (#678). Whole seconds in the state, so the select
/// slice fires once per displayed second.
class _ElapsedClock extends StatelessWidget {
  const new();

  static String format(int totalSeconds) {
    final hours = (totalSeconds ~/ 3600).toString().padLeft(2, '0');
    final minutes = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$hours:$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final elapsed = context.select<TransportClockCubit, int>(
      (cubit) => cubit.state.elapsed.inSeconds,
    );
    final time = format(elapsed);
    return Semantics(
      label: context.l10n.a11yStageElapsed(time),
      child: ExcludeSemantics(
        child: AppText(
          time,
          key: const Key('stage_footer_clock'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: SurfaceTheme.monoFont,
            color: surface.textPrimary,
            fontSize: 28,
            fontFeatures: const [FontFeature.tabularFigures()],
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// `OUT -12.3 dBFS`, `OUT −∞ dBFS` or `OUT CLIP`, start-aligned in a box
/// sized for the longest normal reading, so the level's changes move
/// nothing (#1308).
class _OutputLevel extends StatelessWidget {
  const new();

  /// Seventeen JetBrains Mono characters at 20: `SALIDA -60.0 dBFS`.
  static const double width = 204;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final reading = context.watch<OutputLevelCubit>().state;
    final tenths = reading.tenths;
    final db = tenths == null ? '−∞' : (tenths / 10).toStringAsFixed(1);
    return Semantics(
      label: reading.clip
          ? l10n.a11yStageOutputClip
          : l10n.a11yStageOutputLevel(db),
      child: ExcludeSemantics(
        child: SizedBox(
          width: width,
          child: AppText(
            reading.clip ? l10n.stageOutputClip : l10n.stageOutputLevel(db),
            key: const Key('stage_footer_output'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: SurfaceTheme.monoFont,
              color: reading.clip ? surface.rec : surface.textSecondary,
              fontSize: 20,
              fontWeight: reading.clip ? FontWeight.w700 : FontWeight.w400,
              fontFeatures: const [FontFeature.tabularFigures()],
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// `Loop speed 2×` while the loop plays at another Speed (pen 15/05), from
/// the published factor; nothing at 1×. Every factor takes the width of the
/// widest, so a change of factor moves nothing.
class _LoopSpeedMarker extends StatelessWidget {
  const new();

  /// The widest factor, so every factor takes the same width.
  static const String _widest = '8×';

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final speed = context.select<LooperBloc, SpeedFactor>(
      (bloc) => bloc.state.speed,
    );
    if (speed == SpeedFactor.normal) return const SizedBox.shrink();
    const figure = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      fontSize: 26,
      fontWeight: FontWeight.w600,
      height: 1,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 20),
      child: Semantics(
        key: const Key('stage_footer_speed'),
        label: '${l10n.stageLoopSpeed} ${speedFactorLabel(speed)}',
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          spacing: 10,
          children: [
            AppText(
              l10n.stageLoopSpeed,
              maxLines: 1,
              style: TextStyle(
                fontFamily: SurfaceTheme.displayFont,
                color: surface.textSecondary,
                fontSize: 22,
                height: 1,
              ),
            ),
            Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [
                const Opacity(
                  opacity: 0,
                  child: AppText(_widest, style: figure),
                ),
                AppText(
                  speedFactorLabel(speed),
                  style: figure.copyWith(color: surface.textPrimary),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The loop mode in its bordered pill: `MULTI`, `SYNC`, `BAND`, `SONG`,
/// `FREE`.
class _LoopModePill extends StatelessWidget {
  const new();

  /// The pill's corner.
  static const double _radius = 5;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final mode = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final label = switch (mode) {
      LooperMode.multi => l10n.looperModeMultiLabel,
      LooperMode.sync => l10n.looperModeSyncLabel,
      LooperMode.song => l10n.looperModeSongLabel,
      LooperMode.band => l10n.looperModeBandLabel,
      LooperMode.free => l10n.looperModeFreeLabel,
    };
    return _FooterTarget(
      semanticLabel: l10n.a11yStageLoopMode(label),
      radius: _radius,
      onTap: () => unawaited(openLoopSettings(initial: LoopSettingsTab.mode)),
      child: Container(
        key: const Key('stage_footer_mode'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_radius),
          border: Border.all(color: surface.line),
        ),
        child: AppText(
          label.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: surface.textSecondary,
            fontSize: 22,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// A footer readout as a button (#1653): one encoder stop with the console's
/// pressed state, as tall as the strip so the whole height takes the touch.
class _FooterTarget extends StatelessWidget {
  const new({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.radius = 8,
  });

  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;

  /// The pressed state's corner.
  final double radius;

  @override
  Widget build(BuildContext context) => FocusableTapTarget(
    semanticLabel: semanticLabel,
    borderRadius: radius,
    onTap: onTap,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        // The tap target is the one focus stop.
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(radius),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: StageFooter.height),
          child: Align(widthFactor: 1, child: child),
        ),
      ),
    ),
  );
}
