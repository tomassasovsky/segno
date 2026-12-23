import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/binding/mix_value_scale.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_tempo_panel.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/theme.dart';

/// Hosts the backing panel for the band (SEG-232). The stage has one band,
/// so one host is on screen; `openBackingPanel` (the band's backing pill,
/// the stage menu's Backing track and the Sound view's row) shows its
/// panel through [show], also while no file is loaded.
class StageBackingPanelHost extends StatefulWidget {
  /// Creates a [StageBackingPanelHost] around [child].
  const new({required this.child, super.key});

  /// The band.
  final Widget child;

  /// Shows the panel of the band on screen; nothing without a band (a
  /// foot mode's surface has none).
  static void show() {
    final panel = _StageBackingPanelHostState._onScreen?._panel;
    if (panel == null || panel.isShowing) return;
    StageLayers.dismissOpen();
    panel.show();
  }

  @override
  State<StageBackingPanelHost> createState() => _StageBackingPanelHostState();
}

class _StageBackingPanelHostState extends State<StageBackingPanelHost> {
  /// The host of the band on screen.
  static _StageBackingPanelHostState? _onScreen;

  final OverlayPortalController _panel = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    _onScreen = this;
  }

  @override
  void dispose() {
    if (identical(_onScreen, this)) _onScreen = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _panel,
    overlayChildBuilder: (_) => StageBackingPanelLayer(onClose: _panel.hide),
    child: widget.child,
  );
}

/// The backing panel over the stage (SEG-232, `Backing: the backing
/// panel`), opened from the band's backing pill or the stage menu: the
/// session's backing
/// files, the one playing, Stop and Restart, level and pan, what happens at
/// the end, and where it plays.
class StageBackingPanelLayer extends StatelessWidget {
  /// Creates a [StageBackingPanelLayer].
  const new({required this.onClose, super.key});

  /// Hides the panel, after its closing motion.
  final VoidCallback onClose;

  /// The board's width.
  static const double width = 860;

  @override
  Widget build(BuildContext context) => StagePanelLayer(
    onClose: onClose,
    width: width,
    semanticLabel: context.l10n.stageBackingTitle,
    panelKey: const Key('stage_backing_panel'),
    scrimKey: const Key('stage_backing_panel_scrim'),
    builder: (context, close) => StageBackingPanel(
      onDone: close,
      onRouting: () {
        onClose();
        unawaited(openSound(player: SoundPlayer.backing));
      },
    ),
  );
}

/// The backing panel's contents.
class StageBackingPanel extends StatelessWidget {
  /// Creates a [StageBackingPanel].
  const new({required this.onDone, required this.onRouting, super.key});

  /// Closes the panel.
  final VoidCallback onDone;

  /// Closes the panel and opens Audio routing on its outputs.
  final VoidCallback onRouting;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 24,
    children: [
      const _Head(),
      const _Files(),
      const _Mix(),
      const _End(),
      _Foot(onDone: onDone, onRouting: onRouting),
    ],
  );
}

/// `Backing`, then Stop and Restart.
class _Head extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final loaded = context.select<BackingCubit, bool>(
      (cubit) => cubit.state.backing.loaded != null,
    );
    final backing = context.read<BackingCubit>();
    return Row(
      children: [
        Expanded(
          child: AppText(
            l10n.stageBackingTitle,
            maxLines: 1,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontSize: 34,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        StagePanelButton(
          key: const Key('stage_backing_stop'),
          label: l10n.stageBackingStop,
          width: 140,
          onTap: loaded ? backing.stop : null,
        ),
        const SizedBox(width: 12),
        StagePanelButton(
          key: const Key('stage_backing_restart'),
          label: l10n.stageBackingRestart,
          width: 160,
          onTap: loaded ? () => _restart(backing) : null,
        ),
      ],
    );
  }

  /// Back to the loaded file's start, playing.
  static void _restart(BackingCubit backing) {
    final state = backing.state.backing;
    final loaded = state.loaded;
    if (loaded == null) return;
    backing
      ..select(loaded.digest)
      ..seek(Duration.zero);
    if (!state.player.playing) backing.play();
  }
}

/// The session's files: four rows high, whatever the list holds, so the
/// panel keeps its size; a longer list scrolls. Then where files come from.
class _Files extends StatelessWidget {
  const new();

  static const double _row = 72;
  static const double _gap = 6;
  static const int _rows = 4;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.select<BackingCubit, BackingState>(
      (cubit) => cubit.state.backing,
    );
    final prepared = state.prepared;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      // The board pulls the line 8 up under the list.
      spacing: 16,
      children: [
        SizedBox(
          height: _rows * _row + (_rows - 1) * _gap,
          child: prepared.isEmpty
              ? Center(
                  child: AppText(
                    l10n.stageBackingEmpty,
                    key: const Key('stage_backing_empty'),
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 22,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: EdgeInsets.zero,
                  itemCount: prepared.length,
                  separatorBuilder: (_, _) => const SizedBox(height: _gap),
                  itemBuilder: (context, index) {
                    final item = prepared[index];
                    return _FileRow(
                      key: Key('stage_backing_row_$index'),
                      item: item,
                      state: state,
                    );
                  },
                ),
        ),
        AppText(
          l10n.stageBackingAddHint,
          style: TextStyle(color: context.stagePalette.muted, fontSize: 20),
        ),
      ],
    );
  }
}

/// One file: the loaded one with a play mark on a lit row, the selected
/// one with a ring, a missing one faint with `MISSING`. A tap plays it, or
/// pauses and resumes the one loaded.
class _FileRow extends StatelessWidget {
  const new({required this.item, required this.state, super.key});

  final BackingItem item;
  final BackingState state;

  String _length() {
    final length = state.loaded?.digest == item.digest
        ? state.player.length
        : state.lengths[item.digest];
    if (length == null || length == Duration.zero) return '';
    return '${length.inMinutes}:'
        '${(length.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final missing = state.missing.contains(item.digest);
    final loaded = state.loaded?.digest == item.digest && !missing;
    final selected = !loaded && state.selected == item.digest && !missing;
    final playing = loaded && state.player.playing;
    final backing = context.read<BackingCubit>();
    return StagePanelTap(
      radius: 12,
      semanticLabel: l10n.a11yStageBackingRow(
        item.name,
        missing
            ? l10n.stageBackingMissing
            : playing
            ? l10n.a11yStageBackingPlaying
            : loaded
            ? l10n.a11yStageBackingLoaded
            : l10n.a11yStageBackingOther,
      ),
      onTap: missing
          ? null
          : () => backing
              ..select(item.digest)
              ..play(),
      child: Container(
        height: _Files._row,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: loaded ? context.stagePanelPalette.loadedRow : null,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: loaded
                ? context.stagePanelPalette.pillEdge
                : Colors.transparent,
            width: 2,
          ),
        ),
        child: Row(
          spacing: 16,
          children: [
            SizedBox(
              width: 26,
              child: Center(
                child: loaded
                    ? SizedBox.square(
                        dimension: 24,
                        child: CustomPaint(
                          painter: StageTransportGlyph(
                            playing: playing,
                            stagePalette: context.stagePalette,
                          ),
                        ),
                      )
                    : selected
                    ? Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: context.stagePalette.ink,
                            width: 2,
                          ),
                        ),
                      )
                    : null,
              ),
            ),
            Expanded(
              child: AppText(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: missing
                      ? context.stagePanelPalette.faint
                      : context.stagePalette.ink,
                  fontSize: 26,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (missing)
              AppText(
                l10n.stageBackingMissing.toUpperCase(),
                style: TextStyle(
                  color: context.stagePanelPalette.faint,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              )
            else
              AppText(
                _length(),
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 20,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Level and pan, side by side, 28 apart.
class _Mix extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mix = context
        .select<BackingMixCubit, ({double level, double pan, bool ready})>(
          (cubit) => (
            level: cubit.state.mix.level,
            pan: cubit.state.mix.pan,
            ready: cubit.state.mixReady,
          ),
        );
    final cubit = context.read<BackingMixCubit>();
    return Row(
      spacing: 28,
      children: [
        Expanded(
          child: StagePanelSlider(
            key: const Key('stage_backing_level'),
            label: l10n.stageBackingLevel,
            semanticLabel: l10n.mixerBackingVolume,
            value: mixerTravelFor(mix.level),
            readoutOf: (travel) => stagePanelGain(mixerGainAt(travel)),
            enabled: mix.ready,
            onChanged: (travel) => cubit.setLevel(mixerGainAt(travel)),
            onReset: () => cubit.setLevel(1),
          ),
        ),
        Expanded(
          child: StagePanelSlider(
            key: const Key('stage_backing_pan'),
            label: l10n.routingPan,
            semanticLabel: l10n.mixerBackingPan,
            value: (mix.pan + 1) / 2,
            readoutOf: (value) => stagePanelPan(l10n, value * 2 - 1),
            enabled: mix.ready,
            onChanged: (value) => cubit.setPan(value * 2 - 1),
            onReset: () => cubit.setPan(0),
          ),
        ),
      ],
    );
  }
}

/// At the end: Stop, Repeat or Next.
class _End extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final end = context.select<BackingMixCubit, ({BackingEnd end, bool ready})>(
      (cubit) => (end: cubit.state.mix.end, ready: cubit.state.mixReady),
    );
    return StagePanelSection(
      heading: l10n.stageBackingEnd,
      child: StagePanelChoices<BackingEnd>(
        values: const [BackingEnd.stop, BackingEnd.repeat, BackingEnd.next],
        labelOf: (end) => switch (end) {
          BackingEnd.stop => l10n.stageBackingStop,
          BackingEnd.repeat => l10n.stageBackingRepeat,
          BackingEnd.next => l10n.stageBackingNext,
        },
        keyOf: (end) => Key('stage_backing_end_${end.name}'),
        selected: end.end,
        enabled: end.ready,
        onSelected: context.read<BackingMixCubit>().setEnd,
      ),
    );
  }
}

/// Under a rule: where it plays with the way to Routing, and Done.
class _Foot extends StatelessWidget {
  const new({required this.onDone, required this.onRouting});

  final VoidCallback onDone;
  final VoidCallback onRouting;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mask = context.select<BackingMixCubit, int>(
      (cubit) => cubit.state.mix.outputMask,
    );
    final channels = context.select<LooperBloc, int>(
      (bloc) => bloc.state.status.outputChannels,
    );
    final outputs = [
      for (var bus = 0; bus < 32; bus++)
        if (outputMaskDrivesBus(mask, bus))
          l10n.outputBusLabel(bus, channels: channels),
    ];
    return Container(
      padding: const EdgeInsets.only(top: 18),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.stagePanelPalette.rule)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: StagePanelTap(
                key: const Key('stage_backing_routing'),
                radius: 8,
                onTap: onRouting,
                child: AppText(
                  outputs.isEmpty
                      ? l10n.stageBackingRouteNone
                      : l10n.stageBackingRoute(outputs.join(', ')),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 22,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 24),
          StagePanelButton(
            key: const Key('stage_backing_done'),
            label: l10n.done,
            onTap: onDone,
          ),
        ],
      ),
    );
  }
}
