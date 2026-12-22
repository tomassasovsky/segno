import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/interface_inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/looper/view/sound/sound_outputs.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// Sound (SEG-233, `Sound`): every source on one page, laid out by signal.
/// Live inputs, instruments, the active bank's tracks, and the backing and
/// click down the left, each in a row of the same columns (what it is and
/// its level, its effects, the tracks it records into, when it is heard
/// live, and which outputs it reaches); the outputs down the right.
///
/// A tap on a cell changes it at once and the loops keep playing. A tap on
/// an effects cell opens that chain's editor; its `+` opens the add sheet.
class SoundPage extends StatelessWidget {
  /// Creates a [SoundPage].
  const new({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    // Read once as the page opens: which inputs have 48 V on.
    create: (context) =>
        InterfaceInputsCubit(repository: context.read<LooperRepository>()),
    // A page of its own route: the Material gives its text the theme's
    // typeface.
    child: const Material(color: StagePalette.band, child: SoundView()),
  );
}

/// The Sound page's body.
@visibleForTesting
class SoundView extends StatefulWidget {
  /// Creates a [SoundView].
  const new({super.key});

  @override
  State<SoundView> createState() => _SoundViewState();
}

class _SoundViewState extends State<SoundView> {
  /// The bank whose tracks the table lists; the stage's when it opened.
  late int _bank = context.read<ControlCubit>().state.activeBank;

  void _close() => Navigator.maybePop(context);

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) => _close(),
          ),
        },
        child: ColoredBox(
          color: StagePalette.band,
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: StagePalette.ink),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SoundHeader(onClose: _close),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 24,
                      children: [
                        Expanded(
                          child: _SoundTable(
                            bank: _bank,
                            onBank: (bank) => setState(() => _bank = bank),
                          ),
                        ),
                        SizedBox(
                          width: 470,
                          child: SoundOutputs(
                            onEffects: (destination, {required add}) =>
                                unawaited(
                                  openFx(destination: destination, add: add),
                                ),
                            onInputSetup: () => unawaited(openAudioRouting()),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The 112-high band: close, the title, and what a tap does.
class _SoundHeader extends StatelessWidget {
  const new({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: 112,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: StagePalette.bandRule, width: 2),
        ),
      ),
      child: Row(
        spacing: 12,
        children: [
          Transform.translate(
            offset: const Offset(-12, 0),
            child: StageTap(
              key: const Key('sound_close'),
              semanticLabel: l10n.soundClose,
              borderRadius: 14,
              onTap: onClose,
              child: const SizedBox.square(
                dimension: 64,
                child: Center(
                  child: StageGlyphView(
                    glyph: StageGlyph.close,
                    color: StagePalette.ink,
                    size: 32,
                    stroke: 2.6,
                  ),
                ),
              ),
            ),
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              spacing: 12,
              children: [
                AppText(
                  l10n.stageMenuSound,
                  style: const TextStyle(
                    color: StagePalette.ink,
                    fontSize: 36,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                AppText(
                  l10n.soundHint,
                  style: const TextStyle(color: StagePalette.dim, fontSize: 20),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The table's column widths and gap, as the board's grid sets them.
abstract final class SoundColumns {
  /// Source.
  static const double source = 270;

  /// Effects.
  static const double effects = 240;

  /// Records into track.
  static const double records = 236;

  /// Hear live.
  static const double hear = 318;

  /// Each output.
  static const double output = 80;

  /// Between columns.
  static const double gap = 14;
}

/// One live input row's facts.
/// One source's row: the jack (or instrument slot), whether it is a stereo
/// pair, the tracks it records into, and whether those chips are locked.
typedef SoundInputRow = ({
  int input,
  bool paired,
  List<int> tracks,
  bool locked,
});

/// What the table draws from the looper's state.
typedef SoundTableFacts = ({
  List<SoundInputRow> inputs,
  List<SoundInputRow> instruments,
  List<LiveSource> sources,
  List<int> channels,
  int buses,
  int outputChannels,
  int trackCount,
});

/// What Sound's table draws from [state]. A row's chips lock while a
/// track it records into is arming, capturing or holds its inputs.
SoundTableFacts soundTableFacts(LooperState state) {
  final present = state.status.isConnected && state.status.devicePresent;
  final jacks = present ? state.status.inputChannels : 0;
  final pairs = state.inputSetup.pairs;
  List<int> tracksRecording(int input) => [
    for (final track in state.tracks)
      if (track.lanes.any((lane) => lane.inputChannel == input)) track.channel,
  ];
  bool locked(int input) => state.tracks.any(
    (track) =>
        track.lanes.any((lane) => lane.inputChannel == input) &&
        (state.recordingInputLocks.contains(track.channel) ||
            track.pending ||
            track.isCapturing),
  );
  return (
    inputs: [
      for (var input = 0; input < jacks; input++)
        // The right of a stereo pair is its left's row.
        if (!(input.isOdd && pairs.containsKey(input - 1)))
          (
            input: input,
            paired: input.isEven && pairs.containsKey(input),
            tracks: tracksRecording(input),
            locked: locked(input),
          ),
    ],
    // An instrument's row locks its chips while it records, as a jack's.
    instruments: [
      for (final source in state.liveSources)
        if (present && source.kind == LiveSourceKind.instrument)
          (
            input: source.source,
            paired: false,
            tracks: tracksRecording(source.source),
            locked: locked(source.source),
          ),
    ],
    sources: state.liveSources,
    channels: [for (final track in state.tracks) track.channel],
    buses: present ? state.outputBusCount : 0,
    outputChannels: state.status.outputChannels,
    trackCount: state.tracks.length,
  );
}

/// The left of the page: the column heads, then each section's rows.
class _SoundTable extends StatelessWidget {
  const new({required this.bank, required this.onBank});

  final int bank;
  final ValueChanged<int> onBank;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = context.select<LooperBloc, SoundTableFacts>(
      (b) => soundTableFacts(b.state),
    );
    final outputs = context.watch<OutputsCubit>().state.names;
    // The board draws two destinations; the table has room for two.
    final buses = math.min(facts.buses, 2);
    final bankChannels = [
      for (final channel in facts.channels)
        if (channel ~/ ControlState.tracksPerBank == bank) channel,
    ];
    final otherBank = (bank + 1) % ControlState.bankCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _Grid(
            source: _Head(l10n.soundSource),
            effects: _Head(l10n.soundEffects),
            records: _Head(l10n.soundRecordsInto),
            hear: _Head(l10n.soundHearLive),
            outputs: [
              for (var bus = 0; bus < buses; bus++)
                _Head(
                  l10n.outputName(outputs, bus, channels: facts.outputChannels),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              _Section(title: l10n.soundLiveInputs),
              for (final row in facts.inputs)
                _RowGap(
                  child: _InputSoundRow(
                    key: Key('sound_input_${row.input}'),
                    row: row,
                    sources: facts.sources,
                    trackCount: facts.trackCount,
                    bank: bank,
                    buses: buses,
                    outputChannels: facts.outputChannels,
                  ),
                ),
              if (facts.instruments.isNotEmpty) ...[
                _Section(
                  title: l10n.soundInstruments,
                  note: l10n.soundInstrumentsNote,
                  action: l10n.soundOpenInstruments,
                  onAction: () =>
                      unawaited(openAudioRouting(instruments: true)),
                ),
                for (final row in facts.instruments)
                  _RowGap(
                    child: _InputSoundRow(
                      key: Key('sound_instrument_${row.input}'),
                      row: row,
                      sources: facts.sources,
                      trackCount: facts.trackCount,
                      bank: bank,
                      buses: buses,
                      outputChannels: facts.outputChannels,
                    ),
                  ),
              ],
              _Section(
                title: l10n.soundTracksBank(String.fromCharCode(65 + bank)),
                action: l10n.soundShowBank(String.fromCharCode(65 + otherBank)),
                onAction: () => onBank(otherBank),
              ),
              for (final channel in bankChannels)
                _RowGap(
                  child: _TrackSoundRow(
                    key: Key('sound_track_$channel'),
                    channel: channel,
                    sources: facts.sources,
                    buses: buses,
                    outputChannels: facts.outputChannels,
                  ),
                ),
              // The tracks together, last in Tracks: effects only, as its
              // place is fixed before Main and Monitor (`FxAllTracks`).
              const _RowGap(
                child: _AllTracksSoundRow(key: Key('sound_all_tracks')),
              ),
              _Section(title: l10n.soundBackingAndClick),
              _RowGap(
                child: _PlayerSoundRow(
                  key: const Key('sound_backing'),
                  click: false,
                  buses: buses,
                  outputChannels: facts.outputChannels,
                ),
              ),
              _RowGap(
                child: _PlayerSoundRow(
                  key: const Key('sound_click'),
                  click: true,
                  buses: buses,
                  outputChannels: facts.outputChannels,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The board's 6 between rows.
class _RowGap extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(bottom: 6), child: child);
}

/// A column head.
class _Head extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      color: StagePalette.dim,
      fontSize: 18,
      fontWeight: FontWeight.w700,
    ),
  );
}

/// A section's title in capitals, its note and its link.
class _Section extends StatelessWidget {
  const new({required this.title, this.note, this.action, this.onAction});

  final String title;
  final String? note;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: 12,
      children: [
        AppText(
          title.toUpperCase(),
          style: const TextStyle(
            color: StagePalette.dim,
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: 18 * 0.08,
          ),
        ),
        if (note case final note?)
          AppText(
            note,
            style: const TextStyle(color: StagePalette.faintText, fontSize: 17),
          ),
        const Spacer(),
        if (action case final action?)
          StageTap(
            semanticLabel: action,
            borderRadius: 6,
            onTap: onAction,
            child: AppText(
              '$action ›',
              style: const TextStyle(
                color: StagePalette.soft,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
      ],
    ),
  );
}

/// The board's grid: five fixed columns and one per output.
class _Grid extends StatelessWidget {
  const new({
    required this.source,
    required this.effects,
    required this.records,
    required this.hear,
    required this.outputs,
  });

  final Widget source;
  final Widget effects;
  final Widget records;
  final Widget hear;
  final List<Widget> outputs;

  @override
  Widget build(BuildContext context) => Row(
    spacing: SoundColumns.gap,
    children: [
      SizedBox(width: SoundColumns.source, child: source),
      SizedBox(width: SoundColumns.effects, child: effects),
      SizedBox(width: SoundColumns.records, child: records),
      SizedBox(width: SoundColumns.hear, child: hear),
      for (final output in outputs)
        SizedBox(width: SoundColumns.output, child: output),
    ],
  );
}

/// A 64-high row: outlined in sky while it holds the encoder's focus.
class _RowFrame extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_RowFrame> createState() => _RowFrameState();
}

class _RowFrameState extends State<_RowFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (focused) => setState(() => _focused = focused),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: _focused ? StagePalette.skyGround : StagePalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _focused ? StagePalette.sky : StagePalette.rowEdge,
          width: 2,
        ),
      ),
      child: widget.child,
    ),
  );
}

/// What a source is, beside its level.
class _SourceCell extends StatelessWidget {
  const new({
    required this.name,
    required this.sub,
    required this.level,
    this.dimmed = false,
    this.phantom = false,
  });

  final String name;
  final String sub;

  /// Whether 48 V phantom power is on at this input.
  final bool phantom;

  /// The level bar, drawn live.
  final Widget level;

  /// A muted track's name is grey.
  final bool dimmed;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        spacing: 10,
        children: [
          // One line: the sub is cut before the name.
          Flexible(
            child: AppText.rich(
              TextSpan(
                children: [
                  TextSpan(text: name),
                  if (sub.isNotEmpty)
                    TextSpan(
                      text: '  $sub',
                      style: const TextStyle(
                        color: StagePalette.dim,
                        fontSize: 17,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: dimmed ? StagePalette.muted : StagePalette.ink,
                fontSize: 24,
                fontWeight: FontWeight.w800,
                height: 1.1,
              ),
            ),
          ),
          if (phantom) const _PhantomBadge(),
        ],
      ),
      level,
    ],
  );
}

/// The `48V` badge beside an input with phantom power on.
class _PhantomBadge extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: StagePalette.bar, width: 2),
    ),
    child: const AppText(
      '48V',
      style: TextStyle(
        color: StagePalette.soft,
        fontSize: 14,
        fontWeight: FontWeight.w800,
        height: 1.2,
      ),
    ),
  );
}

/// A chain's groups as named chips, each with its caption, then `+`.
class _EffectsCell extends StatelessWidget {
  const new({required this.destination, this.captions = false});

  final FxDestination destination;

  /// Whether each group says whether it is looped or only heard live: an
  /// input's and an instrument's chain.
  final bool captions;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final address = destination.address;
    if (address == null) return const SizedBox.shrink();
    final groups = fxChainGroups(watchFxChain(context, address));
    // The board clips the chips at the column's edge.
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.centerLeft,
        maxWidth: double.infinity,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            // As many as fit beside the `+`; the editor shows them all.
            for (final group in groups.take(4))
              StageTap(
                semanticLabel: fxGroupName(l10n, group),
                borderRadius: 8,
                onTap: () => unawaited(openFx(destination: destination)),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FxGroupChip(
                      name: fxGroupName(l10n, group),
                      audible: group.audible,
                    ),
                    if (captions)
                      AppText(
                        group.placement == FxPlacement.pre
                            ? l10n.soundLooped
                            : l10n.soundLive,
                        style: const TextStyle(
                          color: StagePalette.dim,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          height: 1,
                        ),
                      ),
                  ],
                ),
              ),
            FxAddCell(
              label: l10n.fxAddEffects,
              onTap: () =>
                  unawaited(openFx(destination: destination, add: true)),
            ),
          ],
        ),
      ),
    );
  }
}

/// The track numbers an input records into.
class _TrackChips extends StatelessWidget {
  const new({
    required this.input,
    required this.tracks,
    required this.trackCount,
    required this.bank,
    required this.locked,
  });

  final int input;
  final List<int> tracks;
  final int trackCount;
  final int bank;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // The four tracks of the bank the table lists, as the board draws them.
    final first = bank * ControlState.tracksPerBank;
    final end = math.min(trackCount, first + ControlState.tracksPerBank);
    return Row(
      spacing: 8,
      children: [
        for (var channel = first; channel < end; channel++)
          _TrackChip(
            number: channel + 1,
            on: tracks.contains(channel),
            label: l10n.soundRecordsIntoTrack(channel + 1),
            onTap: locked
                ? null
                : () => context.read<LooperBloc>().add(
                    LooperRecordingInputChanged(
                      channel,
                      input,
                      selected: !tracks.contains(channel),
                    ),
                  ),
          ),
      ],
    );
  }
}

class _TrackChip extends StatelessWidget {
  const new({
    required this.number,
    required this.on,
    required this.label,
    required this.onTap,
  });

  final int number;
  final bool on;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => StageTap(
    semanticLabel: label,
    selected: on,
    borderRadius: 10,
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      width: 46,
      height: 46,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on ? StagePalette.ink : StagePalette.clear,
        borderRadius: BorderRadius.circular(10),
        border: on ? null : Border.all(color: StagePalette.edge, width: 2),
      ),
      child: AppText(
        '$number',
        style: TextStyle(
          color: on ? StagePalette.band : StagePalette.faintText,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    ),
  );
}

/// Never, Recording, Always: when an input is heard live.
class _HearLive extends StatelessWidget {
  const new({required this.input});

  final int input;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = context.select<MonitorCubit, MonitorMode>(
      (m) => m.state.forInput(input).mode,
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: StageSegmented<MonitorMode>(
        options: [
          (MonitorMode.off, l10n.soundHearNever),
          (MonitorMode.auto, l10n.soundHearRecording),
          (MonitorMode.on, l10n.soundHearAlways),
        ],
        value: mode,
        onChanged: (next) =>
            unawaited(context.read<MonitorCubit>().setMode(input, next)),
      ),
    );
  }
}

/// [mask] with destination [bus] switched: its jacks this device has set,
/// or both of its bits cleared, so a route saved on a wider rig can be
/// switched off here (as Output routing does).
int toggledBusMask(int mask, int bus, {required int channels}) {
  final physical = outputBusMask(bus, channels: channels);
  return mask & physical != 0 ? mask & ~outputBusBits(bus) : mask | physical;
}

/// Whether [mask] reaches destination [bus].
bool reachesBus(int mask, int bus, {required int channels}) =>
    mask & outputBusMask(bus, channels: channels) != 0;

/// One check per output, for a source sent by [mask].
class _OutputChecks extends StatelessWidget {
  const new({
    required this.mask,
    required this.buses,
    required this.outputChannels,
    required this.onMask,
  });

  final int mask;
  final int buses;
  final int outputChannels;
  final ValueChanged<int> onMask;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.watch<OutputsCubit>().state.names;
    return Row(
      spacing: SoundColumns.gap,
      children: [
        for (var bus = 0; bus < buses; bus++)
          SizedBox(
            width: SoundColumns.output,
            child: Align(
              alignment: Alignment.centerLeft,
              child: StageCheck(
                key: Key('sound_send_$bus'),
                on: reachesBus(mask, bus, channels: outputChannels),
                label: l10n.soundSendTo(
                  l10n.outputName(names, bus, channels: outputChannels),
                ),
                onTap: () =>
                    onMask(toggledBusMask(mask, bus, channels: outputChannels)),
              ),
            ),
          ),
      ],
    );
  }
}

/// A live input's or an instrument's row.
class _InputSoundRow extends StatelessWidget {
  const new({
    required this.row,
    required this.sources,
    required this.trackCount,
    required this.bank,
    required this.buses,
    required this.outputChannels,
    super.key,
  });

  final SoundInputRow row;
  final List<LiveSource> sources;
  final int trackCount;

  /// The bank the table lists; its four tracks get chips.
  final int bank;
  final int buses;
  final int outputChannels;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final input = row.input;
    final instrument = input >= kInstrumentSourceBase;
    final names = context.watch<InputsCubit>().state.names;
    final mask = context.select<MonitorCubit, int>(
      (m) => m.state.forInput(input).outputMask,
    );
    final phantom = context.select<InterfaceInputsCubit, bool>(
      (c) => c.state.inputs.phantomSwitches.any(
        (power) => power.on && power.powers(input),
      ),
    );
    return _RowFrame(
      child: Row(
        spacing: SoundColumns.gap,
        children: [
          SizedBox(
            width: SoundColumns.source,
            child: _SourceCell(
              name: l10n.inputName(names, input, sources: sources),
              phantom: phantom,
              sub: instrument
                  ? l10n.routingInstrumentLabel
                  : row.paired
                  ? l10n.soundInputPair(input + 1, input + 2)
                  : l10n.soundInputOne(input + 1),
              level: instrument
                  // The engine meters the jacks, not an instrument's voice.
                  ? const SoundLevelBar(fill: 0)
                  : LiveMeter<double>(
                      key: ValueKey(('sound_input_meter', input)),
                      select: (levels) => meterPeak(
                        row.paired
                            ? math.max(
                                levels.inputPeak(input),
                                levels.inputPeak(input + 1),
                              )
                            : levels.inputPeak(input),
                      ),
                      builder: (_, peak) =>
                          SoundLevelBar(fill: peakMeterFill(peak)),
                    ),
            ),
          ),
          SizedBox(
            width: SoundColumns.effects,
            child: _EffectsCell(
              destination: FxDestination.liveInput(input),
              captions: true,
            ),
          ),
          SizedBox(
            width: SoundColumns.records,
            child: _TrackChips(
              input: input,
              tracks: row.tracks,
              trackCount: trackCount,
              bank: bank,
              locked: row.locked,
            ),
          ),
          SizedBox(
            width: SoundColumns.hear,
            child: _HearLive(input: input),
          ),
          _OutputChecks(
            mask: mask,
            buses: buses,
            outputChannels: outputChannels,
            onMask: (next) => unawaited(
              context.read<MonitorCubit>().setOutputMask(input, next),
            ),
          ),
        ],
      ),
    );
  }
}

/// What a track's row draws.
typedef _TrackFacts = ({List<int> inputs, int mask, bool muted, int laneCount});

_TrackFacts _trackFacts(LooperState state, int channel) {
  final track = state.tracks.where((t) => t.channel == channel).firstOrNull;
  final lanes = track?.lanes ?? const <Lane>[];
  final count = state.laneCounts[channel] ?? 1;
  return (
    inputs: {
      for (final lane in lanes)
        if (lane.inputChannel >= 0) lane.inputChannel,
    }.toList(),
    mask: [
      for (var lane = 0; lane < kMaxLanes; lane++)
        if (lane < count || state.laneOutputs.containsKey((channel, lane)))
          state.laneOutputs[(channel, lane)] ??
              (lane < lanes.length
                  ? lanes[lane].outputMask
                  : const Lane().outputMask),
    ].fold<int>(0, (mask, lane) => mask | lane),
    muted: track?.muted ?? false,
    laneCount: count,
  );
}

/// A track's row: its name, the inputs it records, its level, its chain and
/// its outputs.
class _TrackSoundRow extends StatelessWidget {
  const new({
    required this.channel,
    required this.sources,
    required this.buses,
    required this.outputChannels,
    super.key,
  });

  final int channel;
  final List<LiveSource> sources;
  final int buses;
  final int outputChannels;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = context.select<LooperBloc, _TrackFacts>(
      (b) => _trackFacts(b.state, channel),
    );
    final names = context.watch<TracksCubit>().state.names;
    final inputs = context.watch<InputsCubit>().state.names;
    final from = facts.inputs
        .map((input) => l10n.inputName(inputs, input, sources: sources))
        .join(' + ');
    return _RowFrame(
      child: Row(
        spacing: SoundColumns.gap,
        children: [
          SizedBox(
            width: SoundColumns.source,
            child: _SourceCell(
              name: '${channel + 1} ${l10n.trackName(names, channel)}',
              sub: from.isEmpty ? '' : l10n.soundTrackFrom(from),
              dimmed: facts.muted,
              level: LiveMeter<double>(
                key: ValueKey(('sound_track_meter', channel)),
                select: (levels) => meterPeak(levels.track(channel).peak),
                builder: (_, peak) => SoundLevelBar(fill: peakMeterFill(peak)),
              ),
            ),
          ),
          SizedBox(
            width: SoundColumns.effects,
            child: _EffectsCell(
              destination: FxDestination.recordedTrack(channel),
            ),
          ),
          const SizedBox(width: SoundColumns.records),
          const SizedBox(width: SoundColumns.hear),
          _OutputChecks(
            mask: facts.mask,
            buses: buses,
            outputChannels: outputChannels,
            onMask: (next) => context.read<LooperBloc>().add(
              LooperTrackOutputChanged(channel, next),
            ),
          ),
        ],
      ),
    );
  }
}

/// All tracks: the tracks together, with the loudest track's level, and
/// its effects.
class _AllTracksSoundRow extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) => _RowFrame(
    child: Row(
      spacing: SoundColumns.gap,
      children: [
        SizedBox(
          width: SoundColumns.source,
          child: _SourceCell(
            name: context.l10n.fxAllTracks,
            sub: '',
            level: LiveMeter<double>(
              key: const ValueKey('sound_all_tracks_meter'),
              select: (levels) => meterPeak(
                levels.tracks.fold(0, (peak, t) => math.max(peak, t.peak)),
              ),
              builder: (_, peak) => SoundLevelBar(fill: peakMeterFill(peak)),
            ),
          ),
        ),
        const SizedBox(
          width: SoundColumns.effects,
          child: _EffectsCell(destination: FxDestination.allTracks()),
        ),
      ],
    ),
  );
}

/// The backing's or the click's row.
class _PlayerSoundRow extends StatelessWidget {
  const new({
    required this.click,
    required this.buses,
    required this.outputChannels,
    super.key,
  });

  final bool click;
  final int buses;
  final int outputChannels;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mask = click
        ? context.select<TempoCubit, int>((c) => c.state.clickOutputMask)
        : context.select<BackingMixCubit, int>((c) => c.state.mix.outputMask);
    final bpm = context.select<LooperBloc, double>(
      (b) => b.state.transport.tempoBpm,
    );
    return _RowFrame(
      child: Row(
        spacing: SoundColumns.gap,
        children: [
          SizedBox(
            width: SoundColumns.source,
            child: StageTap(
              // The backing's name opens the backing panel; the click's
              // settings live in the tempo panel.
              onTap: click ? null : () => unawaited(openBackingPanel()),
              semanticLabel: click ? null : l10n.soundBacking,
              borderRadius: 10,
              row: true,
              child: _SourceCell(
                name: click ? l10n.soundClick : l10n.soundBacking,
                sub: click
                    ? l10n.soundClickBpm(bpm.round())
                    : l10n.soundBackingSub,
                // The engine does not meter the players on their own.
                level: const SoundLevelBar(fill: 0),
              ),
            ),
          ),
          const SizedBox(width: SoundColumns.effects),
          const SizedBox(width: SoundColumns.records),
          const SizedBox(width: SoundColumns.hear),
          _OutputChecks(
            mask: mask,
            buses: buses,
            outputChannels: outputChannels,
            onMask: (next) => click
                ? unawaited(context.read<TempoCubit>().setClickOutput(next))
                : context.read<BackingMixCubit>().setOutput(next),
          ),
        ],
      ),
    );
  }
}
