import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/interface_inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/edit_panel/edit_panel.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// The backing's or the click's line under its name: what it plays, or its
/// tempo. Watched.
String watchSoundPlayerSub(BuildContext context, SoundPlayer player) =>
    switch (player) {
      SoundPlayer.backing => context.l10n.soundBackingSub,
      SoundPlayer.click => context.l10n.soundClickBpm(
        context.select<LooperBloc, int>(
          (b) => b.state.transport.tempoBpm.round(),
        ),
      ),
    };

/// Everything that makes or carries sound, as cards (SEG-240, `SoundMap`):
/// the inputs, all eight tracks, the outputs, and the backing and click.
/// The [selected] card, or [player]'s, is the one the panel edits.
class SoundMap extends StatelessWidget {
  /// Creates a [SoundMap].
  const new({
    required this.selected,
    required this.player,
    required this.onSelect,
    required this.onPlayer,
    super.key,
  });

  /// The chain the panel edits, or null while it shows [player].
  final FxDestination? selected;

  /// The player the panel shows, or null.
  final SoundPlayer? player;

  /// Told the card tapped.
  final ValueChanged<FxDestination> onSelect;

  /// Told the backing or the click was tapped.
  final ValueChanged<SoundPlayer> onPlayer;

  /// Whether the panel edits [destination], whatever part of it.
  bool _on(FxDestination destination) {
    final selected = this.selected;
    return selected != null &&
        selected.kind == destination.kind &&
        selected.isAllTracks == destination.isAllTracks &&
        selected.index == destination.index;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rig = context.select<LooperBloc, SoundRig>(
      (b) => SoundRig.of(b.state),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 24,
      children: [
        _Section(
          title: l10n.soundLiveInputs,
          width: 412,
          columns: 2,
          cells: [
            // The instruments follow the inputs.
            for (final source in [...rig.inputs, ...rig.instruments])
              _InputCard(
                key: Key('sound_input_${source.input}'),
                source: source,
                rig: rig,
                selected: _on(FxDestination.liveInput(source.input)),
                onTap: () => onSelect(FxDestination.liveInput(source.input)),
              ),
            const _InputSetupCell(),
          ],
        ),
        _Section(
          title: l10n.soundTracks,
          width: 940,
          columns: 4,
          cells: [
            for (final channel in rig.channels)
              _TrackCard(
                key: Key('sound_track_$channel'),
                channel: channel,
                sources: rig.sources,
                selected: _on(FxDestination.recordedTrack(channel)),
                onTap: () => onSelect(FxDestination.recordedTrack(channel)),
              ),
          ],
          foot: _AllTracksCard(
            selected: _on(const FxDestination.allTracks()),
            onTap: () => onSelect(const FxDestination.allTracks()),
          ),
        ),
        _Section(
          title: l10n.soundOutputs,
          width: 224,
          columns: 1,
          cells: [
            for (var bus = 0; bus < rig.buses; bus++)
              _OutputCard(
                key: Key('sound_output_$bus'),
                bus: bus,
                outputChannels: rig.outputChannels,
                selected: _on(FxDestination.output(bus)),
                onTap: () => onSelect(FxDestination.output(bus)),
              ),
          ],
        ),
        _Section(
          title: l10n.soundBackingAndClick,
          width: 224,
          columns: 1,
          cells: [
            for (final each in SoundPlayer.values)
              _SoundCard(
                key: Key('sound_${each.name}'),
                name: each.label(l10n),
                sub: watchSoundPlayerSub(context, each),
                // The engine does not meter the players on their own.
                level: const _LevelBar(fill: 0),
                selected: player == each,
                onTap: () => onPlayer(each),
              ),
          ],
        ),
      ],
    );
  }
}

/// A title over its cards, [columns] across. Three rows show; more scroll
/// under a soft edge.
class _Section extends StatelessWidget {
  const new({
    required this.title,
    required this.width,
    required this.columns,
    required this.cells,
    this.foot,
  });

  final String title;
  final double width;
  final int columns;
  final List<Widget> cells;

  /// A last row across every column.
  final Widget? foot;

  static const double _cell = 96;
  static const double _gap = 8;
  static const double _rows = 3 * _cell + 2 * _gap;

  /// Room round the cards for the selected one's glow, which a scroll view
  /// would cut.
  static const double _glow = 4;

  @override
  Widget build(BuildContext context) {
    final cell = (width - (columns - 1) * _gap) / columns;
    final rows = (cells.length / columns).ceil();
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 32,
            width: width,
            child: Align(
              alignment: Alignment.topLeft,
              child: FitText(
                title.toUpperCase(),
                least: 0.6,
                style: const TextStyle(
                  color: StagePalette.muted,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                ),
              ),
            ),
          ),
          SizedBox(
            height: _rows,
            child: OverflowBox(
              minWidth: width + 2 * _glow,
              maxWidth: width + 2 * _glow,
              minHeight: _rows + 2 * _glow,
              maxHeight: _rows + 2 * _glow,
              child: ScrollEdgeFade(
                axis: Axis.vertical,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(_glow),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: _gap,
                    children: [
                      for (var row = 0; row < rows; row++)
                        Row(
                          spacing: _gap,
                          children: [
                            for (final each
                                in cells.skip(row * columns).take(columns))
                              SizedBox(width: cell, height: _cell, child: each),
                          ],
                        ),
                      if (foot case final foot?)
                        SizedBox(height: _cell, child: foot),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One card: the name and any badge, a line under it, and its level.
class _SoundCard extends StatefulWidget {
  const new({
    required this.name,
    required this.sub,
    required this.level,
    required this.selected,
    required this.onTap,
    this.fx,
    this.muted = false,
    this.dimmed = false,
    super.key,
  });

  final String name;
  final String sub;

  /// The level bar, drawn live.
  final Widget level;

  /// Whether the panel edits it.
  final bool selected;
  final VoidCallback onTap;

  /// Whether its chain is on; null with no effects.
  final bool? fx;
  final bool muted;

  /// Whether the name is grey: an empty track.
  final bool dimmed;

  @override
  State<_SoundCard> createState() => _SoundCardState();
}

class _SoundCardState extends State<_SoundCard> {
  @override
  void initState() {
    super.initState();
    // The page can open on a card that is scrolled out of its column.
    if (!widget.selected) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Scrolls only as far as brings it into view.
      for (final edge in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        Scrollable.ensureVisible(context, alignmentPolicy: edge);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = widget.selected;
    return StageTap(
      semanticLabel: [
        widget.name,
        widget.sub,
        if (widget.fx case final on?)
          if (on) l10n.soundFxOn else l10n.soundFxOff,
        if (widget.muted) l10n.editPanelStateMuted,
      ].join(', '),
      selected: selected,
      borderRadius: 12,
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? StagePalette.skyGround : StagePalette.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? StagePalette.sky : StagePalette.tileEdge,
            width: 2,
          ),
          boxShadow: [
            BoxShadow(
              color: selected ? StagePalette.skyGlow : StagePalette.clear,
              spreadRadius: 3,
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 28,
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: FitText(
                      widget.name,
                      style: TextStyle(
                        color: widget.dimmed
                            ? StagePalette.faintText
                            : StagePalette.ink,
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                      ),
                    ),
                  ),
                  if (widget.fx case final on?) _FxBadge(on: on),
                  if (widget.muted)
                    const StageGlyphView(
                      glyph: StageGlyph.speakerOff,
                      color: StagePalette.ink,
                      size: 28,
                      stroke: 2.4,
                    ),
                ],
              ),
            ),
            FitText(
              widget.sub,
              style: const TextStyle(
                color: StagePalette.muted,
                fontSize: 20,
                height: 1.1,
              ),
            ),
            widget.level,
          ],
        ),
      ),
    );
  }
}

/// `FX`, filled while the chain is on; `FX off`, outlined, while it is off.
class _FxBadge extends StatelessWidget {
  const new({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) => Container(
    // The board's 9 and 3 less the 2 of the edge, which is drawn inside.
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
    decoration: BoxDecoration(
      color: on ? StagePalette.ink : StagePalette.clear,
      borderRadius: BorderRadius.circular(7),
      border: Border.all(
        color: on ? StagePalette.ink : StagePalette.dashed,
        width: 2,
      ),
    ),
    child: AppText(
      on ? context.l10n.soundFxOn : context.l10n.soundFxOff,
      maxLines: 1,
      style: TextStyle(
        color: on ? StagePalette.band : StagePalette.muted,
        fontSize: 17,
        fontWeight: FontWeight.w800,
        height: 1.21,
      ),
    ),
  );
}

/// A card's 6-high level.
class _LevelBar extends StatelessWidget {
  const new({required this.fill, this.muted = false});

  /// `0..1`.
  final double fill;
  final bool muted;

  @override
  Widget build(BuildContext context) => Container(
    height: 6,
    decoration: BoxDecoration(
      color: StagePalette.meterTrack,
      borderRadius: BorderRadius.circular(3),
    ),
    clipBehavior: Clip.antiAlias,
    alignment: Alignment.centerLeft,
    child: FractionallySizedBox(
      widthFactor: fill.clamp(0, 1),
      heightFactor: 1,
      child: ColoredBox(color: muted ? StagePalette.bar : StagePalette.green),
    ),
  );
}

/// [_LevelBar] over the peak [select] picks from the engine's levels.
class _LiveLevel extends StatelessWidget {
  const new({required this.select, this.muted = false, super.key});

  final double Function(MeterLevels levels) select;
  final bool muted;

  @override
  Widget build(BuildContext context) => LiveMeter<double>(
    select: (levels) => meterPeak(select(levels)),
    builder: (_, peak) => _LevelBar(fill: peakMeterFill(peak), muted: muted),
  );
}

/// Whether [destination]'s chain is on, or null when it has no effects.
/// Watched.
bool? _watchFx(BuildContext context, FxDestination destination) {
  final address = destination.address;
  if (address == null || watchFxChain(context, address).isEmpty) return null;
  return watchFxChainOn(context, address);
}

/// An input's card, or an instrument's.
class _InputCard extends StatelessWidget {
  const new({
    required this.source,
    required this.rig,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final SoundSource source;
  final SoundRig rig;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (:input, :paired) = source;
    final destination = FxDestination.liveInput(input);
    final names = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final phantom = context.select<InterfaceInputsCubit, bool>(
      (c) => c.state.inputs.phantomSwitches.any(
        (power) => power.on && power.powers(input),
      ),
    );
    final jacks = soundJacksText(
      l10n,
      destination,
      paired: paired,
      outputChannels: rig.outputChannels,
    );
    return _SoundCard(
      name: l10n.inputName(names, input, sources: rig.sources),
      sub: phantom ? l10n.soundInputPhantom(jacks) : jacks,
      fx: _watchFx(context, destination),
      level: input >= kInstrumentSourceBase
          // The engine meters the jacks, not an instrument's voice.
          ? const _LevelBar(fill: 0)
          : _LiveLevel(
              key: ValueKey((input, paired)),
              select: (levels) => paired
                  ? math.max(
                      levels.inputPeak(input),
                      levels.inputPeak(input + 1),
                    )
                  : levels.inputPeak(input),
            ),
      selected: selected,
      onTap: onTap,
    );
  }
}

/// `Input setup ›`, the inputs' last cell.
class _InputSetupCell extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.routingTabInputSetup;
    return StageTap(
      key: const Key('sound_input_setup'),
      semanticLabel: label,
      borderRadius: 12,
      onTap: () => unawaited(openInputSetup()),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: StagePalette.sheetEdge, width: 2),
        ),
        child: AppText(
          '$label ›',
          maxLines: 2,
          style: const TextStyle(
            color: StagePalette.soft,
            fontSize: 23,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// A track's card: its number and name, and what it records.
class _TrackCard extends StatelessWidget {
  const new({
    required this.channel,
    required this.sources,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final int channel;
  final List<LiveSource> sources;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final inputs = context
        .select<LooperBloc, TrackRoute>((b) => TrackRoute.of(b.state, channel))
        .inputs;
    final (empty, muted) = context.select<LooperBloc, (bool, bool)>((b) {
      final track = b.state.tracks
          .where((t) => t.channel == channel)
          .firstOrNull;
      return (
        (track?.state ?? TrackState.empty) == TrackState.empty,
        track?.muted ?? false,
      );
    });
    final names = context.select<TracksCubit, List<String>>(
      (c) => c.state.names,
    );
    final inputNames = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    return _SoundCard(
      name: l10n.numberedTrackName(names, channel),
      sub: inputs.isEmpty
          ? l10n.soundTrackNoInput
          : l10n.soundTrackFrom(
              inputs
                  .map((i) => l10n.inputName(inputNames, i, sources: sources))
                  .join(' + '),
            ),
      fx: _watchFx(context, FxDestination.recordedTrack(channel)),
      muted: muted,
      dimmed: empty,
      level: _LiveLevel(
        key: ValueKey(channel),
        muted: muted,
        select: (levels) => levels.track(channel).peak,
      ),
      selected: selected,
      onTap: onTap,
    );
  }
}

/// All tracks: the effects on the tracks together, with the loudest track's
/// level.
class _AllTracksCard extends StatelessWidget {
  const new({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _SoundCard(
    key: const Key('sound_all_tracks'),
    name: context.l10n.fxAllTracks,
    sub: context.l10n.fxAllTracksCaption,
    fx: _watchFx(context, const FxDestination.allTracks()),
    level: _LiveLevel(
      select: (levels) =>
          levels.tracks.fold(0, (peak, track) => math.max(peak, track.peak)),
    ),
    selected: selected,
    onTap: onTap,
  );
}

/// An output's card: its name and its jacks.
class _OutputCard extends StatelessWidget {
  const new({
    required this.bus,
    required this.outputChannels,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final int bus;
  final int outputChannels;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final destination = FxDestination.output(bus);
    final names = context.select<OutputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final muted = context.select<LooperBloc, bool>(
      (b) => b.state.outputSetup.of(bus).muted,
    );
    return _SoundCard(
      name: l10n.outputName(names, bus, channels: outputChannels),
      sub: soundJacksText(
        l10n,
        destination,
        paired: false,
        outputChannels: outputChannels,
      ),
      fx: _watchFx(context, destination),
      muted: muted,
      level: _LiveLevel(
        key: ValueKey((bus, outputChannels)),
        muted: muted,
        select: (levels) => math.max(
          levels.outputChannelPeak(2 * bus),
          2 * bus + 1 < outputChannels
              ? levels.outputChannelPeak(2 * bus + 1)
              : 0,
        ),
      ),
      selected: selected,
      onTap: onTap,
    );
  }
}
