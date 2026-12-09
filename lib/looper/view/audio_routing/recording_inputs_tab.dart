import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_widgets.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/loop_settings/loop_track_names.dart';
import 'package:segno/theme/theme.dart';

/// What the Recording inputs tab draws for the track it is scoped to.
typedef _RecordValues = ({
  int channel,
  List<Lane> lanes,
  int trackCount,
  bool present,
  int inputCount,
  List<int> strayInputs,
  List<int> instruments,
  List<LiveSource> sources,
  Map<int, double> pairs,
  bool locked,
});

_RecordValues _recordValues(LooperState state, int chosen) {
  final trackCount = state.tracks.length;
  final channel = chosen < trackCount ? chosen : 0;
  final track = channel < trackCount ? state.tracks[channel] : null;
  final lanes = track?.lanes ?? const <Lane>[];
  final present = state.status.isConnected && state.status.devicePresent;
  final inputCount = present ? state.status.inputChannels : 0;
  final routed = {
    for (final lane in lanes)
      if (lane.inputChannel >= 0) lane.inputChannel,
  };
  // The instruments beside the jacks (#1197): each one a slot holds, and a
  // removed one only while this track records it, so its card can switch it
  // off.
  final instruments = [
    for (final source in state.liveSources)
      if ((source.kind == LiveSourceKind.instrument && present) ||
          (source.kind != LiveSourceKind.device &&
              routed.contains(source.source)))
        source.source,
  ];
  return (
    channel: channel,
    lanes: lanes,
    trackCount: trackCount,
    present: present,
    inputCount: inputCount,
    // Sources this track records that are neither the open device's jacks nor
    // a listed instrument, so a lane saved on a wider rig keeps a card to
    // switch it off. Without one it is invisible, unclearable, and survives
    // every restart.
    strayInputs:
        routed
            .where((input) => input >= inputCount)
            .where((input) => !instruments.contains(input))
            .toList()
          ..sort(),
    instruments: instruments,
    sources: state.liveSources,
    pairs: state.inputSetup.pairs,
    // The accepted rule: a track's sources are locked while it is armed or
    // capturing, and only that track's are.
    locked:
        state.recordingInputLocks.contains(channel) ||
        (track != null && (track.pending || track.isCapturing)),
  );
}

/// Recording inputs (accepted design, Audio routing): pick a track, then the
/// jacks it records. Choices affect future captures; they never reinterpret
/// which inputs an existing recording holds.
class RecordingInputsTab extends StatefulWidget {
  /// Creates a [RecordingInputsTab].
  const new({super.key});

  @override
  State<RecordingInputsTab> createState() => _RecordingInputsTabState();
}

class _RecordingInputsTabState extends State<RecordingInputsTab> {
  int _channel = 0;

  /// The pen's `routing-record` card: the cards share the content width,
  /// never narrower than this; past that the row scrolls.
  static const double _cardWidth = 360;
  static const double _cardGap = 18;

  /// One selection reaches one admitted, durable/native routing revision.
  void _toggle(int channel, int input, {required bool selected}) {
    context.read<LooperBloc>().add(
      LooperRecordingInputChanged(channel, input, selected: selected),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final values = context.select<LooperBloc, _RecordValues>(
      (bloc) => _recordValues(bloc.state, _channel),
    );
    final named = context.watch<InputsCubit>().state;
    final status = context.read<LooperBloc>().state.status;
    final names =
        status.isConnected &&
            status.devicePresent &&
            named.device == status.deviceName
        ? named.names
        : const <int, String>{};
    final trackNames = trackDisplayNames(context, values.trackCount);
    final recorded = {
      for (final lane in values.lanes)
        if (lane.inputChannel >= 0) lane.inputChannel,
    };
    final available =
        values.lanes.where((l) => l.inputChannel < 0).length +
        kMaxLanes -
        values.lanes.length;
    // The device's jacks, then any jack this track records beyond them, then
    // the instruments, then any instrument slot this track records that no
    // instrument holds.
    final jacks = [
      for (var input = 0; input < values.inputCount; input++) input,
      ...values.strayInputs.where((input) => input < kInstrumentSourceBase),
      ...values.instruments,
      ...values.strayInputs.where((input) => input >= kInstrumentSourceBase),
    ];
    // Whether a new route may name [input]: a jack the device has, or a slot
    // that holds an instrument.
    bool routable(int input) => input < kInstrumentSourceBase
        ? input < values.inputCount
        : values.sources.any(
            (source) =>
                source.source == input &&
                source.kind == LiveSourceKind.instrument,
          );
    // Whether the instrument report names the slot [input], held or removed.
    bool listed(int input) =>
        input >= kInstrumentSourceBase &&
        values.sources.any((source) => source.source == input);
    final width = LoopSettingsFrame.contentWidthOf(context);
    final cardWidth = fillingCardWidth(
      width: width,
      count: jacks.length,
      gap: _cardGap,
      minWidth: _cardWidth,
    );

    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 257,
          child: RoutingTrackScope(
            heading: l10n.loopScopeTracks,
            count: values.trackCount,
            selected: values.channel,
            names: trackNames,
            onSelected: (channel) => setState(() => _channel = channel),
          ),
        ),
        Positioned(
          left: 0,
          top: 377,
          child: LoopSectionLabel(l10n.routingRecordFrom),
        ),
        Positioned(
          left: 0,
          top: 439,
          child: SizedBox(
            width: width,
            height: 180,
            // The cards share the row; more jacks than fit at a legible
            // width scroll rather than shrink.
            child: ListView.separated(
              key: const Key('routing_record_cards'),
              scrollDirection: Axis.horizontal,
              itemCount: jacks.length,
              separatorBuilder: (_, _) => const SizedBox(width: _cardGap),
              itemBuilder: (context, index) {
                final input = jacks[index];
                final on = recorded.contains(input);
                final instrument = input >= kInstrumentSourceBase;
                // A full track can take no more sources. The card says so by
                // going inert rather than by accepting a tap that does
                // nothing.
                final lower = input.isEven ? input : input - 1;
                // An instrument is one mono source; pairs are jacks only.
                final paired = !instrument && values.pairs.containsKey(lower);
                final needed = paired
                    ? [
                        lower,
                        lower + 1,
                      ].where((i) => !recorded.contains(i)).length
                    : 1;
                final full = !on && needed > available;
                return SizedBox(
                  width: cardWidth,
                  child: _InputChoiceCard(
                    key: Key('routing_record_card_$input'),
                    // An instrument has no port: its card says what it is
                    // where a jack's shows its number.
                    ordinal: instrument
                        ? l10n.routingInstrumentLabel
                        : '${input + 1}',
                    // A removed instrument names itself as removed; a slot
                    // no instrument report lists is unavailable, as a jack
                    // the device lacks is.
                    name: routable(input) || listed(input)
                        ? l10n.inputName(names, input, sources: values.sources)
                        : '${l10n.inputName(names, input)} · '
                              '${l10n.routingInputUnavailable}',
                    selected: on,
                    // An open device admits an instrument even when it has
                    // no input jacks of its own.
                    enabled:
                        values.present &&
                        !values.locked &&
                        !full &&
                        (on || routable(input)),
                    onTap: () => _toggle(values.channel, input, selected: !on),
                  ),
                );
              },
            ),
          ),
        ),
        Positioned(
          left: 0,
          top: 649,
          child: switch (values) {
            final it when it.locked => LoopNote(l10n.routingLockedInputs),
            _ when recorded.isEmpty => LoopNote(l10n.routingNoInputs),
            _ when available == 0 => LoopNote(l10n.routingTrackFull(kMaxLanes)),
            _ => const SizedBox.shrink(),
          },
        ),
      ],
    );
  }
}

/// The pen's `routing-input` card: the jack's number (or "Instrument") and
/// name with a check badge that says whether this track records it.
class _InputChoiceCard extends StatelessWidget {
  const new({
    required this.ordinal,
    required this.name,
    required this.selected,
    required this.enabled,
    required this.onTap,
    super.key,
  });

  final String ordinal;
  final String name;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Opacity(
      opacity: enabled ? 1 : surface.disabledOpacity,
      child: Semantics(
        button: true,
        selected: selected,
        enabled: enabled,
        label: name,
        child: LoopFocusable(
          enabled: enabled,
          onActivate: onTap,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? onTap : null,
            child: Container(
              height: 180,
              padding: const EdgeInsets.all(25),
              decoration: BoxDecoration(
                color: selected ? surface.accentSurface : surface.card,
                border: Border.all(
                  color: selected ? surface.borderStrong : surface.borderSubtle,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Stack(
                children: [
                  // The pen's `routing-input-top`: the port number and, centred
                  // beside it, the check.
                  Positioned(
                    left: 0,
                    top: 0,
                    child: AppText(
                      ordinal,
                      style: TextStyle(
                        color: surface.textPrimary,
                        fontSize: 36,
                        height: 1,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    top: 10.5,
                    child: RoutingCheck(selected: selected),
                  ),
                  Positioned(
                    left: 0,
                    top: 76,
                    right: 0,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: AppText(
                        name,
                        style: TextStyle(
                          color: selected
                              ? surface.textPrimary
                              : surface.textSecondary,
                          fontSize: 26,
                          height: 1,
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
  }
}
