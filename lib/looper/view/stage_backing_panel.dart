import 'dart:async';

import 'package:audio_values/audio_values.dart'
    show mixerGainAt, mixerTravelFor;
import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/reorder_grip.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_panel_outputs.dart';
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
/// files, the one playing and how far it is, Clear, Stop and Restart, level
/// and pan, what happens at the end, and where it plays.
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
    builder: (context, close) => StageBackingPanel(onDone: close),
  );
}

/// The backing panel's contents.
class StageBackingPanel extends StatelessWidget {
  /// Creates a [StageBackingPanel].
  const new({required this.onDone, super.key});

  /// Closes the panel.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final mask = context.select<BackingMixCubit, int>(
      (cubit) => cubit.state.mix.outputMask,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        const _Head(),
        const _Position(),
        const _Files(),
        const _Mix(),
        const _End(),
        if (StagePanelOutputs.watchShown(context))
          StagePanelOutputs(
            mask: mask,
            enabled: context.select<BackingMixCubit, bool>(
              (cubit) => cubit.state.mixReady,
            ),
            onMask: context.read<BackingMixCubit>().setOutput,
          ),
        _Foot(onDone: onDone),
      ],
    );
  }
}

/// `Backing`, then Clear, Stop and Restart.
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
          key: const Key('stage_backing_clear'),
          label: l10n.stageBackingClear,
          width: 140,
          onTap: loaded ? () => unawaited(_clear(context)) : null,
        ),
        const SizedBox(width: 12),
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
          onTap: loaded ? backing.restart : null,
        ),
      ],
    );
  }

  /// Asks, then unloads the file; the list stays.
  static Future<void> _clear(BuildContext context) async {
    final l10n = context.l10n;
    final backing = context.read<BackingCubit>();
    final confirmed = await showConfirmSheet(
      context,
      overStage: true,
      title: l10n.stageBackingClearTitle,
      body: l10n.stageBackingClearBody,
      confirmLabel: l10n.stageBackingClear,
    );
    if (confirmed) backing.clear();
  }
}

/// How far into the loaded file it is; a touch or a drag moves it there,
/// playing or paused as it was.
class _Position extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (:file, :at, :length) = context
        .select<BackingCubit, ({String? file, Duration at, Duration length})>((
          cubit,
        ) {
          final backing = cubit.state.backing;
          return (
            file: backing.player.loaded ?? backing.loaded?.digest,
            at: backing.loaded == null
                ? Duration.zero
                : backing.player.positionTime,
            length: backing.loaded == null
                ? Duration.zero
                : backing.player.length,
          );
        });
    final backing = context.read<BackingCubit>();
    return KeyedSubtree(
      key: const Key('stage_backing_position'),
      child: StagePanelSlider(
        subject: file,
        label: l10n.stageBackingPosition,
        value: length > Duration.zero
            ? at.inMicroseconds / length.inMicroseconds
            : 0,
        readoutOf: (travel) =>
            '${backingTime(length * travel)} / ${backingTime(length)}',
        enabled: length > Duration.zero,
        onChanged: (travel) => backing.seek(length * travel),
      ),
    );
  }
}

/// What the list shows of the player: all but how far it has played, which
/// changes many times a second.
typedef _FilesView = ({
  List<BackingItem> prepared,
  String? loaded,
  String? selected,
  Set<String> missing,
  Map<String, Duration> lengths,
  bool playing,
  Duration length,
});

/// The session's files: four rows high, whatever the list holds, so the
/// panel keeps its size; a longer list scrolls. A row's grip moves it.
class _Files extends StatelessWidget {
  const new();

  static const double _row = 64;
  static const double _gap = 6;
  static const int _rows = 4;

  @override
  Widget build(BuildContext context) {
    final view = context.select<BackingCubit, _FilesView>((cubit) {
      final backing = cubit.state.backing;
      return (
        prepared: backing.prepared,
        loaded: backing.loaded?.digest,
        selected: backing.selected,
        missing: backing.missing,
        lengths: backing.lengths,
        playing: backing.player.playing,
        length: backing.player.length,
      );
    });
    final prepared = view.prepared;
    final backing = context.read<BackingCubit>();
    final scale = StagePanelScale.of(context);
    const height = _rows * _row + (_rows - 1) * _gap;
    return SizedBox(
      height: height,
      child: prepared.isEmpty
          ? Center(
              child: AppText(
                context.l10n.stageBackingEmpty,
                key: const Key('stage_backing_empty'),
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 22,
                ),
              ),
            )
          // The list follows a finger in screen pixels, so it is laid out at
          // its size on the screen and drawn back up to the panel's. An
          // overlay of its own keeps the row in hand inside it.
          : LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                return FittedBox(
                  child: SizedBox(
                    width: width * scale,
                    height: height * scale,
                    child: Overlay.wrap(
                      child: ReorderableListView.builder(
                        padding: EdgeInsets.zero,
                        buildDefaultDragHandles: false,
                        onReorderItem: (from, to) =>
                            backing.move(prepared[from].digest, to),
                        proxyDecorator: (child, _, _) => ColoredBox(
                          color: context.stagePalette.sheet,
                          child: child,
                        ),
                        itemCount: prepared.length,
                        itemBuilder: (context, index) {
                          final item = prepared[index];
                          final gap = index == prepared.length - 1 ? 0.0 : _gap;
                          return SizedBox(
                            key: ValueKey(item.digest),
                            height: (_row + gap) * scale,
                            child: FittedBox(
                              child: SizedBox(
                                width: width,
                                height: _row + gap,
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: _FileRow(
                                    index: index,
                                    item: item,
                                    view: view,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

/// One file: its grip, then the loaded one with a play mark on a lit row,
/// the selected one with a ring, a missing one faint with `MISSING`, then
/// its remove button. A tap plays it, or pauses and resumes the one loaded.
class _FileRow extends StatelessWidget {
  const new({required this.index, required this.item, required this.view});

  final int index;
  final BackingItem item;
  final _FilesView view;

  String _length() {
    final length = view.loaded == item.digest
        ? view.length
        : view.lengths[item.digest];
    if (length == null || length == Duration.zero) return '';
    return backingTime(length);
  }

  /// Asks, then takes the file off the list; the audio file stays.
  Future<void> _remove(BuildContext context) async {
    final l10n = context.l10n;
    final backing = context.read<BackingCubit>();
    final confirmed = await showConfirmSheet(
      context,
      overStage: true,
      title: l10n.stageBackingRemoveTitle(item.name),
      body: l10n.stageBackingRemoveBody,
      confirmLabel: l10n.stageBackingRemove,
    );
    if (confirmed) backing.remove(item.digest);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final missing = view.missing.contains(item.digest);
    final loaded = view.loaded == item.digest && !missing;
    final selected = !loaded && view.selected == item.digest && !missing;
    final playing = loaded && view.playing;
    final backing = context.read<BackingCubit>();
    return Container(
      height: _Files._row,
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
        children: [
          const SizedBox(width: 4),
          ReorderGrip(index: index, color: context.stagePanelPalette.faint),
          Expanded(
            child: StagePanelTap(
              key: Key('stage_backing_row_$index'),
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
              child: SizedBox(
                height: _Files._row,
                child: Row(
                  children: [
                    const SizedBox(width: 4),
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
                    const SizedBox(width: 12),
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
                    const SizedBox(width: 16),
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
            ),
          ),
          StagePanelTap(
            key: Key('stage_backing_remove_$index'),
            radius: 12,
            semanticLabel: l10n.a11yStageBackingRemove(item.name),
            onTap: () => unawaited(_remove(context)),
            child: SizedBox(
              width: 64,
              height: _Files._row,
              child: Center(
                child: StageGlyphView(
                  glyph: StageGlyph.close,
                  color: context.stagePalette.muted,
                ),
              ),
            ),
          ),
        ],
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

/// Under a rule: where files come from, then Done.
class _Foot extends StatelessWidget {
  const new({required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.only(top: 18),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.stagePanelPalette.rule)),
      ),
      child: Row(
        children: [
          Expanded(
            child: AppText(
              l10n.stageBackingAddHint,
              style: TextStyle(color: context.stagePalette.muted, fontSize: 20),
            ),
          ),
          const SizedBox(width: 16),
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
