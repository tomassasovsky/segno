import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// The two independently paged sources of the performance Mixer.
enum FootMixerDomain {
  /// Recorded track playback.
  tracks,

  /// Live monitoring of the open device's inputs and the instruments
  /// (#1197).
  inputs,
}

/// The complete accepted Mixer action vocabulary, shared by display/dispatch.
enum FootMixerAction {
  /// Advance recording on the normal transport cursor.
  recordPlay,

  /// Stop recorded tracks.
  stop,

  /// Return to normal Tracks.
  exit,

  /// Select the current page's physical channel slot.
  selectChannel,

  /// Toggle the current page's physical channel mute.
  toggleMute,

  /// Reduce selected physical gain by five percentage points.
  decrease,

  /// Increase selected physical gain by five percentage points.
  increase,

  /// Restore selected gain to unity.
  reset,

  /// Advance the local four-channel page.
  nextPage,

  /// Switch Tracks/Inputs.
  switchDomain,
}

/// One physical pedal's semantics; Control alone supplies gesture timing.
class FootMixerPedal {
  /// Creates one static role in the accepted ten-pedal layout.
  const new(this.press, {this.hold, this.slot, this.immediate = false});

  /// Short action, either at contact or matching release.
  final FootMixerAction press;

  /// Configured-threshold action, consuming the later short release.
  final FootMixerAction? hold;

  /// Visible channel slot, resolved when the action fires.
  final int? slot;

  /// Whether the short action fires immediately on contact.
  final bool immediate;
}

/// Transient selection only; gain and mute remain owned by the repositories.
class FootMixerSelection extends Equatable {
  /// Creates the local Mixer selection.
  const new({
    this.domain = FootMixerDomain.tracks,
    this.page = 0,
    this.channel,
  });

  /// Current source domain.
  final FootMixerDomain domain;

  /// Local four-channel page, independent of the normal track bank.
  final int page;

  /// Selected hardware/track channel, or null on an empty page.
  final int? channel;

  @override
  List<Object?> get props => [domain, page, channel];
}

/// One visible physical channel slot, including disabled empty tracks.
class FootMixerChannel extends Equatable {
  /// Creates a channel reading from current repository facts.
  const new({
    required this.channel,
    required this.available,
    required this.gain,
    required this.muted,
    this.monitorMode,
    this.live = false,
  });

  /// Absolute zero-based channel.
  final int channel;

  /// Whether selecting/editing this slot is allowed.
  final bool available;

  /// Confirmed physical gain (Tracks 0–2, Inputs 0–1).
  final double gain;

  /// Accepted mute intent; independent of gain and monitor mode.
  final bool muted;

  /// Live-monitor intent for Inputs; null for Tracks.
  final MonitorMode? monitorMode;

  /// Whether Auto/On currently opens the live-monitor gate, before mute.
  final bool live;

  @override
  List<Object?> get props => [
    channel,
    available,
    gain,
    muted,
    monitorMode,
    live,
  ];
}

/// Shared semantic read model for captions, touch and physical pedal feedback.
class FootMixerProjection extends Equatable {
  /// Creates a complete projection.
  const new({
    required this.selection,
    required this.channels,
    required this.channelCount,
    this.jackCount = 0,
  });

  /// Selection normalized against the current source inventory.
  final FootMixerSelection selection;

  /// Exactly four slots; channels beyond inventory are disabled.
  final List<FootMixerChannel> channels;

  /// Actual source inventory size, not the configured-monitor map size.
  final int channelCount;

  /// How many of the Inputs inventory's first positions are the device's
  /// jacks; the instruments follow them (#1197). Zero for Tracks.
  final int jackCount;

  /// The channel a slot past the inventory carries: no source has it, so it
  /// never matches a selection.
  static const int noChannel = -1;

  /// One role table drives captions, dispatch and physical selection LEDs.
  static const pedalRoles = <PedalButton, FootMixerPedal>{
    PedalButton.recPlay: FootMixerPedal(
      FootMixerAction.recordPlay,
      immediate: true,
    ),
    PedalButton.stop: FootMixerPedal(FootMixerAction.stop, immediate: true),
    PedalButton.mode: FootMixerPedal(FootMixerAction.exit, immediate: true),
    PedalButton.undo: FootMixerPedal(
      FootMixerAction.decrease,
      hold: FootMixerAction.reset,
    ),
    PedalButton.clear: FootMixerPedal(
      FootMixerAction.increase,
      hold: FootMixerAction.reset,
    ),
    PedalButton.bank: FootMixerPedal(
      FootMixerAction.nextPage,
      hold: FootMixerAction.switchDomain,
    ),
    PedalButton.track1: FootMixerPedal(
      FootMixerAction.selectChannel,
      hold: FootMixerAction.toggleMute,
      slot: 0,
    ),
    PedalButton.track2: FootMixerPedal(
      FootMixerAction.selectChannel,
      hold: FootMixerAction.toggleMute,
      slot: 1,
    ),
    PedalButton.track3: FootMixerPedal(
      FootMixerAction.selectChannel,
      hold: FootMixerAction.toggleMute,
      slot: 2,
    ),
    PedalButton.track4: FootMixerPedal(
      FootMixerAction.selectChannel,
      hold: FootMixerAction.toggleMute,
      slot: 3,
    ),
  };

  /// Number of local pages (an empty source retains one disabled page).
  int get pageCount => footMixerPages(channelCount);

  /// The selected available channel, when any exists on this page.
  FootMixerChannel? get selected => channels
      .where((slot) => slot.available && slot.channel == selection.channel)
      .firstOrNull;

  /// Whether a press or a hold of [button] does something now: what the
  /// screen's card reads. Rec/Play and Stop do their looper jobs here.
  bool usable(PedalButton button) => switch (pedalRoles[button]!) {
    FootMixerPedal(:final slot?) => channels[slot].available,
    FootMixerPedal(
      press: FootMixerAction.decrease || FootMixerAction.increase,
    ) =>
      selected != null,
    _ => true,
  };

  /// Domain gain ceiling in physical units.
  double get maximumGain => selection.domain == FootMixerDomain.tracks ? 2 : 1;

  /// Whether one complete upward 5% step fits; off-grid values stay off-grid.
  bool get canIncrease =>
      selected != null && selected!.gain + .05 <= maximumGain + 1e-9;

  /// Whether one complete downward 5% step fits.
  bool get canDecrease => selected != null && selected!.gain - .05 >= -1e-9;

  @override
  List<Object?> get props => [selection, channels, channelCount, jackCount];
}

/// The most pages either domain has: every source, four to a page.
const int kFootMixerMaxPages = (kMaxSources + 3) ~/ 4;

/// How many pages [count] sources take, four to a page: one, empty, for none.
int footMixerPages(int count) =>
    ((count + 3) ~/ 4).clamp(1, kFootMixerMaxPages);

/// Whether [input] of the Inputs inventory can be worked on: not a jack that
/// carries a loopback capture.
bool footMixerInputAvailable(LooperState looper, int input) =>
    input >= kMaxChannels ||
    (looper.status.excludedInputMask & (1 << input)) == 0;

/// How many jacks lead the Inputs inventory: the device's input channels.
int footMixerJacks(LooperState looper) =>
    looper.status.inputChannels.clamp(0, kMaxChannels);

/// The channels of [domain] in page order: for Inputs the open device's jacks
/// (a loopback capture keeps its position, unavailable), then the instrument
/// sources while a device is open, as Output routing lists them (#1197); for
/// Tracks the eight track channels.
List<int> footMixerChannels(LooperState looper, FootMixerDomain domain) =>
    switch (domain) {
      FootMixerDomain.tracks => [for (var c = 0; c < 8; c++) c],
      FootMixerDomain.inputs => [
        for (var c = 0; c < footMixerJacks(looper); c++) c,
        if (looper.status.isConnected && looper.status.devicePresent)
          for (final source in looper.liveSources)
            if (source.kind == LiveSourceKind.instrument) source.source,
      ],
    };

/// The channel at [slot] of [selection]'s page, or null past the inventory.
int? footMixerSlotChannel(
  LooperState looper,
  FootMixerSelection selection,
  int slot,
) => footMixerChannels(
  looper,
  selection.domain,
).elementAtOrNull(selection.page * 4 + slot);

/// Projects only control facts; meter/transport position never enters equality.
FootMixerProjection projectFootMixer(
  LooperState looper,
  FootMixerSelection selection, {
  required Map<int, InputMonitor> monitors,
}) {
  final inputs = selection.domain == FootMixerDomain.inputs;
  final order = footMixerChannels(looper, selection.domain);
  final count = order.length;
  final page = selection.page.clamp(0, footMixerPages(count) - 1);
  final slots = <FootMixerChannel>[];
  for (var index = 0; index < 4; index++) {
    final position = page * 4 + index;
    // A position past the inventory carries no channel, unavailable.
    final channel = position < count
        ? order[position]
        : FootMixerProjection.noChannel;
    if (inputs) {
      final monitor = monitors[channel] ?? InputMonitor(input: channel);
      final live = switch (monitor.mode) {
        MonitorMode.off => false,
        MonitorMode.on => true,
        MonitorMode.auto => looper.tracks.any(
          (track) =>
              (track.pending || track.isCapturing) &&
              track.lanes.any((lane) => lane.inputChannel == channel),
        ),
      };
      slots.add(
        FootMixerChannel(
          channel: channel,
          available:
              position < count && footMixerInputAvailable(looper, channel),
          gain: monitor.volume,
          muted: monitor.muted,
          monitorMode: monitor.mode,
          live: live,
        ),
      );
    } else {
      final track = looper.tracks
          .where((track) => track.channel == channel)
          .firstOrNull;
      slots.add(
        FootMixerChannel(
          channel: channel,
          available: track?.hasContent ?? false,
          gain: track?.volume ?? 1,
          muted: track?.muted ?? false,
        ),
      );
    }
  }
  final selected =
      slots
          .where((slot) => slot.available && slot.channel == selection.channel)
          .firstOrNull ??
      slots.where((slot) => slot.available).firstOrNull;
  return FootMixerProjection(
    selection: FootMixerSelection(
      domain: selection.domain,
      page: page,
      channel: selected?.channel,
    ),
    channels: List.unmodifiable(slots),
    channelCount: count,
    jackCount: inputs ? footMixerJacks(looper) : 0,
  );
}
