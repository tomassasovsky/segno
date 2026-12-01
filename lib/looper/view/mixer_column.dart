import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/binding/mix_value_scale.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/bloc/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/audio_routing/input_setup_tab.dart'
    show routingPlacementLabel;
import 'package:segno/looper/view/loop_count_words.dart';
import 'package:segno/looper/view/looper_meter_state.dart';
import 'package:segno/looper/view/rename_track_dialog.dart';
import 'package:segno/looper/view/signal_graph/signal_style.dart';
import 'package:segno/looper/view/slot_row.dart';
import 'package:segno/looper/view/track_column.dart'
    show PrimaryCrown, SlotFigure, TrackColumn;
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/looper/view/tracks_commands.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

import 'package:segno_engine/segno_engine.dart' show FadeImage, TrackState;

/// One track's Mixer strip (accepted design, the Mixer view): its name and
/// meta, Mute, Solo and the FX pair, its pan, and a stereo meter with the
/// level's own marker riding on it.
///
/// A LIVE view of the ambient [LooperBloc] for `track.channel`, like
/// `TrackColumn`: the meter and the playhead subscribe to their own values in
/// their own leaves, so a level tick redraws two bars rather than the strip.
///
/// The level marker sits ON the meter rather than beside it as a fader,
/// because that is what the accepted design draws: one control, over the
/// thing it governs. Dragging it anywhere in the meter's height sets the
/// level; the meter keeps metering underneath.
class MixerColumn extends StatelessWidget {
  /// Creates a [MixerColumn].
  const new({
    required this.track,
    required this.name,
    required this.selected,
    required this.mode,
    this.isPrimary = false,
    this.bars,
    this.beats,
    super.key,
  });

  /// The track this strip draws. Its live fields may be a tick stale; the
  /// meter and the progress bar read their own.
  final Track track;

  /// The track's display name.
  final String name;

  /// Whether this is the cursor's track.
  final bool selected;

  /// The interaction mode, which colours the meter as it does elsewhere.
  final InteractionMode mode;

  /// Whether this track wears the crown.
  final bool isPrimary;

  /// The track's length in bars, when the grid knows it.
  final int? bars;

  /// The track's length in whole beats when its bars are not whole (a Divide
  /// of a sole loop, #1168), else null.
  final int? beats;

  /// The strip padding, and the height of every fixed part between the
  /// meter and the edges. A COLUMN, not absolute offsets: the pen's strip is
  /// 858 tall and a desktop window is not, and a strip laid out by `top:`
  /// would push its meter off the bottom rather than shrink it.
  ///
  /// The ring, padding and info block are the Track view's, so the track
  /// number and the bars/layers row stay put when the stage switches between
  /// Track and Mixer (#1590 STG-2).
  static const double padding = TrackColumn.padding;
  static const double borderWidth = TrackColumn.border;
  static const double _infoHeight = TrackColumn.infoHeight;
  static const double _buttonsHeight = 54;
  static const double _panHeight = 89;
  static const double _captionHeight = 24;
  static const double _labelsHeight = 16;
  static const double _gap = 14;
  static const double _captionGap = 12;

  /// The pen's small-button height, its bypass width, the pan bar's own
  /// height and the level marker's thickness.
  static const double buttonHeight = _buttonsHeight;
  static const double panHeight = 54;
  static const double markerHeight = 4;

  /// The pan word's fixed slot (#1308): `Paneo` at 22 (65.4 in Inter, the
  /// longest translation); the readout takes the rest of the row.
  static const double panLabelWidth = 68;

  /// The gain readout's fixed slot (#1308): eight JetBrains Mono characters
  /// at 22, `−60.0 dB`.
  static const double gainReadoutWidth = 108;

  /// What the stage's dB scale aligns to, the same contract `TrackColumn`
  /// publishes: the scale lines up with the meter, not with the strip.
  static const double meterTopInset =
      borderWidth +
      padding +
      _infoHeight +
      _gap +
      _buttonsHeight +
      _gap +
      _panHeight +
      _gap +
      _captionHeight +
      _captionGap;
  static const double meterBottomInset =
      borderWidth +
      padding +
      _gap +
      _labelsHeight +
      _gap +
      TrackProgressBar.height;

  /// The compact fit keeps enough logical meter height for all eight dB marks.
  /// At 800×600 the row scales from this height as one unit, including scales.
  static const double minimumHeight = 700;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final looper = Theme.of(context).extension<LooperTheme>()!;
    final l10n = context.l10n;
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final meterState = looperMeterStateOf(track.state, muted: track.muted);
    final barColor = looper.meterColor(meterState, mode: mode);

    final content = Container(
      decoration: BoxDecoration(
        color: looper.tileBackground,
        borderRadius: BorderRadius.circular(17),
        border: Border.all(
          color:
              trackNoticeRing(context, track.channel) ??
              (selected ? surface.onAccent : surface.card),
          width: borderWidth,
        ),
      ),
      padding: const EdgeInsets.all(padding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: _infoHeight,
            child: _StripInfo(
              track: track,
              name: name,
              isPrimary: isPrimary,
              bars: bars,
              beats: beats,
            ),
          ),
          const SizedBox(height: _gap),
          SizedBox(
            height: _buttonsHeight,
            child: _StripButtons(track: track),
          ),
          const SizedBox(height: _gap),
          SizedBox(
            height: _panHeight,
            child: _StripPan(
              track: track,
              cursor: cursor,
              routeCurrent: routeCurrent,
            ),
          ),
          const SizedBox(height: _gap),
          // The fader stays in reach while this track has a message: the
          // strip only rings, and the top bar says it (#1562).
          Expanded(
            child: _StripMeter(
              track: track,
              cursor: cursor,
              routeCurrent: routeCurrent,
              color: barColor,
              clipColor: looper.recordColor,
            ),
          ),
          const SizedBox(height: _gap),
          SizedBox(
            height: _labelsHeight,
            child: _StripSideLabels(
              left: l10n.routingPairLeft,
              right: l10n.routingPairRight,
            ),
          ),
          const SizedBox(height: _gap),
          TrackProgressBar(
            key: Key('mixer_progress_${track.channel}'),
            channel: track.channel,
            color: barColor,
          ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight >= minimumHeight) return content;
        return FittedBox(
          child: SizedBox(
            width: constraints.maxWidth,
            height: minimumHeight,
            child: content,
          ),
        );
      },
    );
  }
}

/// The strip's head: the crown, the name (which renames on tap) and the meta
/// row the Track view already prints.
class _StripInfo extends StatelessWidget {
  const new({
    required this.track,
    required this.name,
    required this.isPrimary,
    required this.bars,
    required this.beats,
  });

  final Track track;
  final String name;
  final bool isPrimary;
  final int? bars;

  /// The track's length in whole beats when its bars are not whole (a Divide
  /// of a sole loop, #1168), else null.
  final int? beats;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Center(
            child: FocusableTapTarget(
              key: Key('mixer_name_${track.channel}'),
              semanticLabel: l10n.a11yRenameTrack(name),
              onTap: () => showRenameTrackDialog(
                context: context,
                cubit: context.read<TracksCubit>(),
                channel: track.channel,
                current: context.read<TracksCubit>().state.nameOf(
                  track.channel,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isPrimary) ...[
                    const PrimaryCrown(size: 28),
                    const SizedBox(width: 12),
                  ],
                  Flexible(
                    child: AppText(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: SurfaceTheme.displayFont,
                        color: surface.textPrimary,
                        fontSize: 32,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        FocusableTapTarget(
          key: Key('mixer_select_${track.channel}'),
          semanticLabel: l10n.controlTrackSwitchName(track.channel + 1),
          selected: context.select<ControlCubit, bool>(
            (cubit) => cubit.state.cursor == track.channel,
          ),
          onTap: () => context.read<ControlCubit>().selectTrack(track.channel),
          child: _StripMeta(
            channel: track.channel,
            layers: track.layers,
            bars: bars,
            beats: beats,
          ),
        ),
      ],
    );
  }
}

/// The strip's meta row: the track number, its bars and its layers, in the
/// Track view's own words.
class _StripMeta extends StatelessWidget {
  const new({
    required this.channel,
    required this.layers,
    required this.bars,
    required this.beats,
  });

  final int channel;
  final int layers;
  final int? bars;

  /// The track's length in whole beats when its bars are not whole (a Divide
  /// of a sole loop, #1168), else null.
  final int? beats;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final figure = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: surface.textSecondary,
      fontSize: 24,
      height: 1,
    );
    final unit = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: surface.textTertiary,
      fontSize: 17,
      height: 1,
    );
    final count = loopCountWords(l10n, bars: bars, beats: beats);
    return Semantics(
      label: l10n.a11yStageTrackMeta(
        channel + 1,
        count.spoken,
        l10n.stageLayersFigure(layers),
      ),
      child: ExcludeSemantics(
        // Fixed slots (#1308), as the Track view's meta row.
        child: SlotRow(
          key: Key('mixer_meta_$channel'),
          minWidth: 200,
          spacing: 12,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          slots: [
            RowSlot(
              width: 30,
              child: AppText(
                '${channel + 1}',
                maxLines: 1,
                overflow: TextOverflow.clip,
                style: TextStyle(
                  fontFamily: SurfaceTheme.displayFont,
                  color: surface.textTertiary,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1,
                ),
              ),
            ),
            RowSlot(
              child: SlotFigure(
                figure: count.figure,
                unit: count.unit,
                figureStyle: figure,
                unitStyle: unit,
                gap: 6,
              ),
            ),
            RowSlot(
              child: SlotFigure(
                figure: '$layers',
                unit: l10n.stageLayersUnit(layers),
                figureStyle: figure,
                unitStyle: unit,
                gap: 6,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mute, Solo and the FX pair. Mute and Solo are independent facts: a soloed
/// track that is also muted stays silent, which is why neither button reads
/// the other's state.
///
/// The pen's widths (`Mixer / Tile`): Mute and Solo 102 each, the FX pair
/// 147 (edit 97 + bypass 50), 9 apart. Flex keeps those proportions in any
/// strip width.
class _StripButtons extends StatelessWidget {
  const new({required this.track});

  final Track track;

  /// The pen's flex units: Mute, Solo, FX edit and bypass, and their gaps.
  static const double _mute = 102;
  static const double _edit = 97;
  static const double _bypass = 50;
  static const double _units = 2 * _mute + _edit + _bypass;
  static const double _gaps = 18;

  /// Room a label or glyph keeps from its button's edges.
  static const double _inset = 12;

  /// One scale for every label and glyph in the row, so a narrow strip
  /// shrinks them together instead of each by its own word length.
  double _scale(BuildContext context, double width) {
    final l10n = context.l10n;
    final unit = math.max(0, width - _gaps) / _units;
    double fit(String text, double units) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: _StripButton.labelStyle(1)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final room = units * unit - _inset;
      final width = painter.width;
      painter.dispose();
      return width <= 0 ? 1 : room / width;
    }

    return [
      1.0,
      fit(l10n.mixerMute, _mute),
      fit(l10n.mixerSolo, _mute),
      fit(l10n.stageFxMarker, _edit),
      (_bypass * unit - _inset) / _StripButton.iconSize,
    ].reduce(math.min).clamp(0.1, 1.0);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = _scale(context, constraints.maxWidth);
      final l10n = context.l10n;
      final bloc = context.read<LooperBloc>();
      final channel = track.channel;
      return Row(
        children: [
          Expanded(
            flex: 102,
            child: _StripButton(
              key: Key('mixer_mute_$channel'),
              scale: scale,
              label: l10n.mixerMute,
              on: track.muted,
              semanticLabel: track.muted
                  ? l10n.a11yMixerUnmute(channel + 1)
                  : l10n.a11yMixerMute(channel + 1),
              onTap: () => bloc.add(LooperMuteToggled(channel)),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            flex: 102,
            child: _StripButton(
              key: Key('mixer_solo_$channel'),
              scale: scale,
              label: l10n.mixerSolo,
              on: track.solo,
              semanticLabel: track.solo
                  ? l10n.a11yMixerUnsolo(channel + 1)
                  : l10n.a11yMixerSolo(channel + 1),
              onTap: () => bloc.add(LooperTrackSoloToggled(channel)),
              // Clearing every Solo at once has no control of its own in the
              // accepted design, and the stage already uses a long press for
              // its second action (a tile's long press stops the track). One
              // gesture, on the control it is about.
              onLongPress: () => bloc.add(const LooperSoloCleared()),
              longPressLabel: l10n.a11yMixerClearSolo,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            flex: 147,
            child: _StripFxPair(track: track, scale: scale),
          ),
        ],
      );
    },
  );
}

/// One of the strip's small state buttons: lit when [on], dimmed and inert
/// without an [onTap]. Shows [label], or [icon] when there is no label, at
/// the row's shared [scale].
class _StripButton extends StatelessWidget {
  const new({
    required this.on,
    required this.semanticLabel,
    required this.onTap,
    required this.scale,
    this.label,
    this.icon,
    this.radius = const BorderRadius.all(Radius.circular(10)),
    this.onLongPress,
    this.longPressLabel,
    super.key,
  });

  /// The pen's label size and glyph size.
  static const double fontSize = 22;
  static const double iconSize = 28;

  /// The label style at [scale]; [color] is left to the caller.
  static TextStyle labelStyle(double scale, [Color? color]) => TextStyle(
    fontFamily: SurfaceTheme.displayFont,
    color: color,
    fontSize: fontSize * scale,
    fontWeight: FontWeight.w600,
    height: 1,
  );

  final String? label;
  final IconData? icon;
  final double scale;
  final bool on;
  final String semanticLabel;
  final VoidCallback? onTap;
  final BorderRadius radius;
  final VoidCallback? onLongPress;
  final String? longPressLabel;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final color = on ? surface.textPrimary : surface.textSecondary;
    final label = this.label;
    final button = FocusableTapTarget(
      semanticLabel: semanticLabel,
      selected: on,
      onTap: onTap,
      onLongPress: onLongPress,
      customSemanticsActions: {
        if (onLongPress != null && longPressLabel != null)
          CustomSemanticsAction(label: longPressLabel!): onLongPress!,
      },
      borderRadius: 10,
      child: Container(
        height: MixerColumn.buttonHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? surface.accentSurface : surface.card,
          border: Border.all(
            color: on ? surface.borderStrong : surface.borderSubtle,
          ),
          borderRadius: radius,
        ),
        child: label != null
            ? AppText(label, maxLines: 1, style: labelStyle(scale, color))
            : Icon(icon, size: iconSize * scale, color: color),
      ),
    );
    if (onTap != null) return button;
    return Opacity(opacity: surface.disabledOpacity, child: button);
  }
}

/// The track's FX pair (pen `Mixer / Tile`, `stage-fx-control`): FX opens the
/// Effects editor at this track's whole-track chain; the power button beside
/// it bypasses that chain.
///
/// The pair is on every strip, as the pen draws it: an empty chain is where
/// an effect gets added, so FX always opens the editor. The bypass only has
/// something to switch while the chain holds an effect; without one it is
/// dimmed and inert, as the pen draws it on a strip with no effects.
///
/// The bypass is a TOGGLE event, never a computed set: `track` here is the
/// polled snapshot, a poll behind any flip another surface just made.
class _StripFxPair extends StatelessWidget {
  const new({required this.track, required this.scale});

  final Track track;

  /// The row's shared label scale.
  final double scale;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final channel = track.channel;
    final hasChain = track.effects.isNotEmpty;
    final on = hasChain && track.chainEnabled;
    return Row(
      children: [
        Expanded(
          flex: 97,
          child: _StripButton(
            key: Key('mixer_fx_edit_$channel'),
            scale: scale,
            label: l10n.stageFxMarker,
            on: false,
            semanticLabel: l10n.a11yMixerEditFx(channel + 1),
            radius: const BorderRadius.horizontal(left: Radius.circular(10)),
            onTap: () => unawaited(
              openFx(destination: FxDestination.recordedTrack(channel)),
            ),
          ),
        ),
        Expanded(
          flex: 50,
          child: _StripButton(
            key: Key('mixer_fx_$channel'),
            scale: scale,
            icon: LucideIcons.power,
            on: on,
            semanticLabel: on
                ? l10n.a11yMixerBypassFx(channel + 1)
                : l10n.a11yMixerEnableFx(channel + 1),
            radius: const BorderRadius.horizontal(right: Radius.circular(10)),
            onTap: hasChain
                ? () {
                    TracksCommands(context).announceFxChainToggle(channel);
                    context.read<LooperBloc>().add(
                      LooperTrackChainToggled(channel),
                    );
                  }
                : null,
          ),
        ),
      ],
    );
  }
}

/// Where the track sits between the two jacks, with its readout.
class _StripPan extends StatefulWidget {
  const new({
    required this.track,
    required this.cursor,
    required this.routeCurrent,
  });

  final Track track;
  final int cursor;
  final bool routeCurrent;

  @override
  State<_StripPan> createState() => _StripPanState();
}

class _StripPanState extends State<_StripPan> {
  /// The pen's label row inside the 89-high pan block: 25 + 10 + 54.
  static const double _labelHeight = 25;

  /// The value being dragged, so the readout follows the finger without
  /// persisting one write per pointer move; `null` between touches.
  double? _drag;

  @override
  void didUpdateWidget(_StripPan oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The rig has spoken: a pan that moved from anywhere else (a session
    // load, a pedal binding, Reset mixer) ends the preview rather than being
    // overwritten by it.
    if (widget.track.pan != oldWidget.track.pan ||
        widget.cursor != oldWidget.cursor ||
        widget.routeCurrent != oldWidget.routeCurrent) {
      _drag = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final pan = _drag ?? widget.track.pan;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The pen's own label height, fixed: left to its natural size the
        // row is a pixel or two over on some faces and the block that has to
        // add up to 89 does not.
        SizedBox(
          height: _labelHeight,
          // Fixed slots (#1308): `Center`, `5% left` and `100% right` leave
          // the word put.
          child: SlotRow(
            key: Key('mixer_pan_row_${widget.track.channel}'),
            minWidth: 160,
            spacing: 8,
            slots: [
              RowSlot(
                width: MixerColumn.panLabelWidth,
                child: AppText(
                  l10n.routingPan,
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
              RowSlot(
                alignment: AlignmentDirectional.centerEnd,
                child: AppText(
                  routingPlacementLabel(l10n, pan),
                  key: Key('mixer_pan_readout_${widget.track.channel}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: SurfaceTheme.displayFont,
                    color: surface.textPrimary,
                    fontSize: 22,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    height: 1,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _StripPanBar(
          key: ValueKey((
            'pan',
            widget.track.channel,
            widget.track.pan,
            widget.cursor,
            widget.routeCurrent,
          )),
          channel: widget.track.channel,
          pan: pan,
          onChanged: (v) => setState(() => _drag = v),
          onCancel: () => setState(() => _drag = null),
          onCommit: (v) {
            setState(() => _drag = null);
            context.read<LooperBloc>().add(
              LooperTrackPanChanged(widget.track.channel, pan: v),
            );
          },
        ),
      ],
    );
  }
}

/// The pan bar: a fill from the centre out, with a centre tick under it.
///
/// Not the Loop settings slider: that one takes a fixed pen width and fills
/// from the left, which reads as a level rather than a placement. A pan wants
/// its centre marked and its fill to grow from there.
class _StripPanBar extends StatefulWidget {
  const new({
    required this.channel,
    required this.pan,
    required this.onChanged,
    required this.onCommit,
    required this.onCancel,
    super.key,
  });

  final int channel;
  final double pan;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onCommit;
  final VoidCallback onCancel;

  @override
  State<_StripPanBar> createState() => _StripPanBarState();
}

class _StripPanBarState extends State<_StripPanBar> {
  bool _editing = false;
  bool _touchActive = false;
  double? _preview;

  double _panAt(double dx, double width) =>
      width <= 0 ? 0 : (dx / width * 2 - 1).clamp(-1.0, 1.0);

  void _cancel() {
    if (!_editing && !_touchActive) return;
    _editing = false;
    _touchActive = false;
    _preview = null;
    widget.onCancel();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      if (_editing) {
        _editing = false;
        widget.onCommit(_preview ?? widget.pan);
        _preview = null;
      } else {
        _editing = true;
        _preview = widget.pan;
        widget.onChanged(widget.pan);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _editing) {
      _cancel();
      return KeyEventResult.handled;
    }
    if (!_editing) return KeyEventResult.ignored;
    final delta = switch (key) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => 0.05,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => -0.05,
      _ => 0.0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    _preview = ((_preview ?? widget.pan) + delta).clamp(-1.0, 1.0);
    widget.onChanged(_preview!);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return Focus(
          onKeyEvent: _handleKey,
          onFocusChange: (focused) {
            if (!focused) _cancel();
          },
          child: Builder(
            builder: (context) => Semantics(
              slider: true,
              label: l10n.a11yMixerPan(widget.channel + 1),
              value: routingPlacementLabel(l10n, widget.pan),
              increasedValue: routingPlacementLabel(
                l10n,
                (widget.pan + 0.05).clamp(-1.0, 1.0),
              ),
              decreasedValue: routingPlacementLabel(
                l10n,
                (widget.pan - 0.05).clamp(-1.0, 1.0),
              ),
              onIncrease: () =>
                  widget.onCommit((widget.pan + 0.05).clamp(-1.0, 1.0)),
              onDecrease: () =>
                  widget.onCommit((widget.pan - 0.05).clamp(-1.0, 1.0)),
              child: GestureDetector(
                key: Key('mixer_pan_${widget.channel}'),
                behavior: HitTestBehavior.opaque,
                // On the LIFT, not the press: a press that wrote would commit
                // wherever the finger landed before a drag had a chance to move
                // it, so every drag would write twice.
                onTapUp: (d) =>
                    widget.onCommit(_panAt(d.localPosition.dx, width)),
                onHorizontalDragStart: (d) {
                  _touchActive = true;
                  _preview = _panAt(d.localPosition.dx, width);
                  widget.onChanged(_preview!);
                },
                onHorizontalDragUpdate: (d) {
                  if (_touchActive) {
                    _preview = _panAt(d.localPosition.dx, width);
                    widget.onChanged(_preview!);
                  }
                },
                onHorizontalDragEnd: (_) {
                  if (!_touchActive) return;
                  if (ModalRoute.of(context)?.isCurrent == false) {
                    _cancel();
                    return;
                  }
                  _touchActive = false;
                  widget.onCommit(_preview ?? widget.pan);
                  _preview = null;
                },
                onHorizontalDragCancel: _cancel,
                // Double-tap returns pan to centre.
                onDoubleTap: () {
                  _preview = null;
                  widget.onCommit(0);
                },
                child: SizedBox(
                  height: MixerColumn.panHeight,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: surface.meterTrack,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                      // Fill grows from the centre towards the chosen side.
                      Positioned(
                        left: widget.pan < 0
                            ? width / 2 + widget.pan * width / 2
                            : width / 2,
                        width: (widget.pan.abs() * width / 2).clamp(
                          0.0,
                          width / 2,
                        ),
                        top: 0,
                        bottom: 0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: surface.controlStrong,
                            // Only the extended end is rounded; the edge at
                            // the centre stays square against the tick.
                            borderRadius: widget.pan < 0
                                ? const BorderRadius.horizontal(
                                    left: Radius.circular(8),
                                  )
                                : const BorderRadius.horizontal(
                                    right: Radius.circular(8),
                                  ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: width / 2 - 1,
                        top: 0,
                        bottom: 0,
                        width: 2,
                        child: ColoredBox(color: surface.borderStrong),
                      ),
                      if (Focus.of(context).hasFocus)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: surface.warning,
                                  width: 3,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The level's caption: the word and the gain the marker below is at.
class _StripGainCaption extends StatelessWidget {
  const new({required this.volume, required this.channel, required this.fade});

  final double volume;
  final int channel;

  /// The saved level stays the readout; an attenuating Fade replaces only the
  /// caption, so the number never pretends to be the audible level.
  final FadeImage fade;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final cue = fade.amount != fade.target
        ? l10n.mixerFading
        : fade.amount <= 0
        ? l10n.footFadeFadedOut
        : fade.amount < 1
        ? l10n.mixerFadeLevel((fade.amount * 100).round())
        : null;
    // Fixed slots (#1308): the cue changing from `Level` to `Fade 40%` or
    // the gain from `−∞` to `−60.0 dB` moves neither.
    return SlotRow(
      key: Key('mixer_gain_row_$channel'),
      minWidth: 160,
      spacing: 8,
      slots: [
        RowSlot(
          child: AppText(
            cue ?? l10n.mixerLevel,
            key: Key('mixer_gain_caption_$channel'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: SurfaceTheme.displayFont,
              color: cue == null ? surface.textSecondary : surface.warning,
              fontSize: 22,
              height: 1,
            ),
          ),
        ),
        RowSlot(
          width: MixerColumn.gainReadoutWidth,
          alignment: AlignmentDirectional.centerEnd,
          child: AppText(
            signalGainReadout(volume),
            key: Key('mixer_gain_readout_$channel'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: signalMono(
              color: surface.textPrimary,
              size: 22,
            ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
      ],
    );
  }
}

/// The two sides' labels under the meter.
class _StripSideLabels extends StatelessWidget {
  const new({required this.left, required this.right});

  final String left;
  final String right;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: context.surface.textTertiary,
      fontSize: 17,
      height: 1,
    );
    return Row(
      children: [
        Expanded(
          child: Center(child: AppText(left, style: style)),
        ),
        Expanded(
          child: Center(child: AppText(right, style: style)),
        ),
      ],
    );
  }
}

/// The strip's meter: two lanes of live level, the unity tick, and the
/// level's own marker riding over both.
///
/// One target. Dragging anywhere in the meter's height sets the level, and
/// the marker follows; the lanes keep metering underneath. That is what the
/// accepted design draws — a control over the thing it governs rather than a
/// fader beside it — and it is why the meter is a `Stack` rather than a
/// `Row` of bars.
class _StripMeter extends StatefulWidget {
  const new({
    required this.track,
    required this.cursor,
    required this.routeCurrent,
    required this.color,
    required this.clipColor,
  });

  final Track track;
  final int cursor;
  final bool routeCurrent;
  final Color color;
  final Color clipColor;

  @override
  State<_StripMeter> createState() => _StripMeterState();
}

class _StripMeterState extends State<_StripMeter> {
  double? _drag;
  bool _editing = false;
  bool _touchActive = false;

  // Gain and the measured dBFS meter have different upper bounds. Both use
  // logarithmic travel; the meter's shared side scale remains -60..0 dBFS.
  double _fraction(double gain) => mixerTravelFor(gain);

  double _gainAt(double dy, double height) {
    if (height <= MixerColumn.markerHeight) return 0;
    final fraction = (1 - dy / height).clamp(0.0, 1.0);
    return mixerGainAt(fraction);
  }

  void _cancel() {
    if (!_editing && !_touchActive) return;
    _editing = false;
    _touchActive = false;
    setState(() => _drag = null);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      if (_editing) {
        _editing = false;
        _commit(_drag ?? widget.track.volume);
      } else {
        _editing = true;
        setState(() => _drag = widget.track.volume);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _editing) {
      _cancel();
      return KeyEventResult.handled;
    }
    if (!_editing) return KeyEventResult.ignored;
    final delta = switch (key) {
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowRight => 0.02,
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowLeft => -0.02,
      _ => 0.0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    final next = (_fraction(_drag ?? widget.track.volume) + delta).clamp(
      0.0,
      1.0,
    );
    setState(() => _drag = _gainAt((1 - next) * 100, 100));
    return KeyEventResult.handled;
  }

  @override
  void didUpdateWidget(_StripMeter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.track.volume != oldWidget.track.volume ||
        widget.cursor != oldWidget.cursor ||
        widget.routeCurrent != oldWidget.routeCurrent) {
      _drag = null;
      _editing = false;
      _touchActive = false;
    }
  }

  void _commit(double gain) {
    _editing = false;
    _touchActive = false;
    setState(() => _drag = null);
    context.read<LooperBloc>().add(
      LooperVolumeChanged(widget.track.channel, gain),
    );
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final channel = widget.track.channel;
    final gain = _drag ?? widget.track.volume;
    return Column(
      children: [
        SizedBox(
          height: MixerColumn._captionHeight,
          child: _StripGainCaption(
            volume: gain,
            channel: channel,
            fade: widget.track.fade,
          ),
        ),
        const SizedBox(height: MixerColumn._captionGap),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final height = constraints.maxHeight;
              final travel = math
                  .max(0, height - MixerColumn.markerHeight)
                  .toDouble();
              final unity = (travel * (1 - _fraction(1))).clamp(0.0, travel);
              final marker = (travel * (1 - _fraction(gain))).clamp(
                0.0,
                travel,
              );
              return Stack(
                children: [
                  Positioned.fill(
                    child: TrackStereoMeter(
                      channel: channel,
                      color: widget.color,
                      hasContent: widget.track.hasContent,
                      frozen: widget.track.state == TrackState.stopped,
                      clipColor: widget.clipColor,
                    ),
                  ),
                  Positioned.fill(
                    child: Focus(
                      onKeyEvent: _handleKey,
                      onFocusChange: (focused) {
                        if (!focused) _cancel();
                      },
                      child: Builder(
                        builder: (context) => Semantics(
                          slider: true,
                          label: l10n.a11yMixerLevel(channel + 1),
                          value: signalGainReadout(gain),
                          increasedValue: signalGainReadout(
                            _gainAt(
                              (1 - (_fraction(gain) + 0.02).clamp(0.0, 1.0)) *
                                  100,
                              100,
                            ),
                          ),
                          decreasedValue: signalGainReadout(
                            _gainAt(
                              (1 - (_fraction(gain) - 0.02).clamp(0.0, 1.0)) *
                                  100,
                              100,
                            ),
                          ),
                          onIncrease: () => _commit(
                            _gainAt(
                              (1 - (_fraction(gain) + 0.02).clamp(0.0, 1.0)) *
                                  100,
                              100,
                            ),
                          ),
                          onDecrease: () => _commit(
                            _gainAt(
                              (1 - (_fraction(gain) - 0.02).clamp(0.0, 1.0)) *
                                  100,
                              100,
                            ),
                          ),
                          child: KeyedSubtree(
                            key: ValueKey((
                              channel,
                              widget.track.volume,
                              widget.cursor,
                              widget.routeCurrent,
                            )),
                            child: GestureDetector(
                              key: Key('mixer_level_$channel'),
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (d) =>
                                  _commit(_gainAt(d.localPosition.dy, height)),
                              onVerticalDragStart: (d) {
                                _touchActive = true;
                                setState(
                                  () => _drag = _gainAt(
                                    d.localPosition.dy,
                                    height,
                                  ),
                                );
                              },
                              onVerticalDragUpdate: (d) {
                                if (_touchActive) {
                                  setState(
                                    () => _drag = _gainAt(
                                      d.localPosition.dy,
                                      height,
                                    ),
                                  );
                                }
                              },
                              onVerticalDragEnd: (_) {
                                if (!_touchActive) return;
                                if (ModalRoute.of(context)?.isCurrent ==
                                    false) {
                                  _cancel();
                                  return;
                                }
                                _commit(_drag ?? widget.track.volume);
                              },
                              onVerticalDragCancel: _cancel,
                              // Double-tap returns gain to unity.
                              onDoubleTap: () => _commit(1),
                              child: Stack(
                                children: [
                                  Positioned(
                                    left: -MixerColumn.padding,
                                    right: -MixerColumn.padding,
                                    top: unity,
                                    height: 1,
                                    child: ColoredBox(
                                      key: Key('mixer_unity_$channel'),
                                      color: surface.borderHairline,
                                    ),
                                  ),
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    top: marker,
                                    height: MixerColumn.markerHeight,
                                    child: ColoredBox(
                                      key: Key('mixer_level_marker_$channel'),
                                      color: surface.onAccent,
                                    ),
                                  ),
                                  if (Focus.of(context).hasFocus)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              color: surface.warning,
                                              width: 3,
                                            ),
                                          ),
                                        ),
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
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
