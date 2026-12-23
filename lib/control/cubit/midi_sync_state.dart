part of 'midi_sync_cubit.dart';

/// Something to tell the performer once.
enum MidiSyncNoticeKind {
  /// The saved settings could not be read: the defaults apply.
  settingsUnreadable,

  /// A change was not saved: the previous setting stands.
  saveFailed,

  /// The source cannot change while a track records.
  sourceLocked,

  /// The source could not be used: the previous one stands.
  sourceRefused,

  /// A Session opened at the MIDI clock's tempo instead of its own.
  sessionTempoSkipped,

  /// The source's clock was lost.
  clockLost,

  /// The clock changed the tempo, and a track that keeps its recorded speed
  /// is off it. Told once for each source selected.
  trackDetached,
}

/// What a lost clock did, the most important first.
enum ClockLossEffect {
  /// It ended a take that no loop length could hold whole.
  takeCut,

  /// It ended a take or an overdub, which is kept.
  takeEnded,

  /// It cancelled a take that was about to start.
  startCancelled,

  /// It cancelled the count-in of loops that were about to play.
  playCancelled,

  /// The loops play on at the last tempo.
  loopsPlay,

  /// The loops stopped.
  loopsStopped,
}

/// One notice. [number] tells two of the same kind apart.
class MidiSyncNotice extends Equatable {
  /// Creates a [MidiSyncNotice].
  const new(this.kind, {required this.number, this.bpm, this.loss});

  /// What happened.
  final MidiSyncNoticeKind kind;

  /// Counts the notices.
  final int number;

  /// The Session's tempo, for [MidiSyncNoticeKind.sessionTempoSkipped].
  final double? bpm;

  /// What was lost, for [MidiSyncNoticeKind.clockLost].
  final ClockLossEffect? loss;

  @override
  List<Object?> get props => [kind, number, bpm, loss];
}

/// A device the page lists; one that is away is still shown while it is
/// selected or set up.
typedef MidiSyncDevice = ({String id, String name, bool connected});

/// The MIDI clock settings, the devices there are for them, and what the
/// clock is doing.
class MidiSyncState extends Equatable {
  /// Creates a [MidiSyncState].
  const new({
    required this.connection,
    required this.outputDevices,
    this.settings = const MidiSyncSettings(),
    this.loaded = false,
    this.saving = false,
    this.clock = const ClockStatus(),
    this.offsetDraft,
    this.notice,
  });

  /// The MIDI inputs.
  final MidiConnection connection;

  /// The MIDI outputs plugged in now.
  final List<MidiOutputDevice> outputDevices;

  /// The settings in force.
  final MidiSyncSettings settings;

  /// Whether the saved settings were read. Nothing changes before.
  final bool loaded;

  /// Whether a change is being saved. Later ones wait for it.
  final bool saving;

  /// What the clock follower holds.
  final ClockStatus clock;

  /// The offset being edited or saved, and its output.
  final ({String id, int offsetMs})? offsetDraft;

  /// The last notice.
  final MidiSyncNotice? notice;

  /// Whether another device is selected to set the tempo.
  bool get isExternal => settings.source != null;

  /// Whether the selected source is plugged in.
  bool get sourceConnected =>
      connection.devices.any((device) => device.id == settings.source?.id);

  /// The devices that can set the tempo, the selected one also while away.
  List<MidiSyncDevice> get sources {
    final present = {for (final d in connection.devices) d.id: d.name};
    return [
      for (final MapEntry(key: id, value: name) in present.entries)
        (id: id, name: name, connected: true),
      if (settings.source case final source?
          when !present.containsKey(source.id))
        (id: source.id, name: source.name, connected: false),
    ];
  }

  /// The outputs, those that are sent the clock also while away.
  List<MidiSyncDevice> get outputs {
    final present = {for (final d in outputDevices) d.id: d.name};
    return [
      for (final MapEntry(key: id, value: name) in present.entries)
        (id: id, name: name, connected: true),
      for (final MapEntry(key: id, value: output) in settings.outputs.entries)
        if (output.clock && !present.containsKey(id))
          (id: id, name: output.name, connected: false),
    ];
  }

  /// Whether the output [id] is plugged in but would not open, as when
  /// another program has it. It is tried again while it is used.
  bool outputBlocked(String id) => outputDevices.any(
    (device) =>
        device.id == id &&
        !device.open &&
        ((settings.outputs[id]?.clock ?? false) ||
            (settings.thru && device.isDin)),
  );

  /// What the output [id] is sent; null for one that is not listed.
  MidiSyncOutput? outputOf(String id) {
    for (final device in outputs) {
      if (device.id != id) continue;
      return settings.outputs[id]?.copyWith(name: device.name) ??
          MidiSyncOutput(name: device.name);
    }
    return null;
  }

  /// This state with the given values changed.
  MidiSyncState copyWith({
    MidiConnection? connection,
    List<MidiOutputDevice>? outputDevices,
    MidiSyncSettings? settings,
    bool? loaded,
    bool? saving,
    ClockStatus? clock,
    MidiSyncNotice? notice,
  }) => MidiSyncState(
    connection: connection ?? this.connection,
    outputDevices: outputDevices ?? this.outputDevices,
    settings: settings ?? this.settings,
    loaded: loaded ?? this.loaded,
    saving: saving ?? this.saving,
    clock: clock ?? this.clock,
    offsetDraft: offsetDraft,
    notice: notice ?? this.notice,
  );

  /// This state with [draft] as the offset being edited, or none.
  MidiSyncState withOffsetDraft(({String id, int offsetMs})? draft) =>
      MidiSyncState(
        connection: connection,
        outputDevices: outputDevices,
        settings: settings,
        loaded: loaded,
        saving: saving,
        clock: clock,
        offsetDraft: draft,
        notice: notice,
      );

  @override
  List<Object?> get props => [
    connection,
    outputDevices,
    settings,
    loaded,
    saving,
    clock,
    offsetDraft,
    notice,
  ];
}
