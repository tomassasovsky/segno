import 'dart:convert';

import 'package:equatable/equatable.dart';

/// The device whose MIDI clock sets the tempo. Its name is kept so the page can
/// name it while it is away.
typedef MidiSyncSource = ({String id, String name});

/// What one MIDI output is sent.
class MidiSyncOutput extends Equatable {
  /// Creates a [MidiSyncOutput]; nothing is sent by default.
  const new({
    required this.name,
    this.clock = false,
    this.playStop = false,
    this.offsetMs = 0,
  });

  /// The furthest the sent clock is moved either way, in milliseconds.
  static const int maxOffsetMs = 10;

  /// The device's name when it was last changed here.
  final String name;

  /// Whether it is sent the clock.
  final bool clock;

  /// Whether it is also sent Start and Stop, while [clock] is on.
  final bool playStop;

  /// How much later (or earlier, below 0) Segno's own clock goes out.
  final int offsetMs;

  /// This output with the given values changed.
  MidiSyncOutput copyWith({
    String? name,
    bool? clock,
    bool? playStop,
    int? offsetMs,
  }) => MidiSyncOutput(
    name: name ?? this.name,
    clock: clock ?? this.clock,
    playStop: playStop ?? this.playStop,
    offsetMs: offsetMs ?? this.offsetMs,
  );

  @override
  List<Object?> get props => [name, clock, playStop, offsetMs];
}

/// The console's MIDI clock settings (#1228). They belong to the console and
/// its cables, not to a Session.
class MidiSyncSettings extends Equatable {
  /// Creates [MidiSyncSettings]; Segno's own clock, sent nowhere, by default.
  const new({
    this.source,
    this.followTransport = false,
    this.stopLoopsOnLoss = false,
    this.outputs = const {},
    this.thru = false,
  });

  /// Reads what [encode] wrote. Throws a [FormatException] for anything else.
  factory decode(String raw) {
    if (jsonDecode(raw) case {
      'source': final Object? source,
      'followTransport': final bool followTransport,
      'stopLoopsOnLoss': final bool stopLoopsOnLoss,
      'outputs': final Map<String, dynamic> outputs,
      'thru': final bool thru,
    }) {
      return MidiSyncSettings(
        source: switch (source) {
          null => null,
          {'id': final String id, 'name': final String name}
              when id.isNotEmpty =>
            (id: id, name: name),
          _ => throw const FormatException('Invalid saved MIDI clock source'),
        },
        followTransport: followTransport,
        stopLoopsOnLoss: stopLoopsOnLoss,
        outputs: {
          for (final MapEntry(key: id, value: output) in outputs.entries)
            id: switch (output) {
              {
                'name': final String name,
                'clock': final bool clock,
                'playStop': final bool playStop,
                'offsetMs': final int offsetMs,
              }
                  when id.isNotEmpty &&
                      offsetMs.abs() <= MidiSyncOutput.maxOffsetMs =>
                MidiSyncOutput(
                  name: name,
                  clock: clock,
                  playStop: playStop,
                  offsetMs: offsetMs,
                ),
              _ => throw const FormatException(
                'Invalid saved MIDI clock output',
              ),
            },
        },
        thru: thru,
      );
    }
    throw const FormatException('Invalid saved MIDI clock settings');
  }

  /// The device whose clock sets the tempo; null for Segno's own.
  final MidiSyncSource? source;

  /// Whether that device's Start, Stop and Continue play and stop the loops.
  final bool followTransport;

  /// Whether the loops stop when the clock is lost, instead of playing on.
  final bool stopLoopsOnLoss;

  /// What each output is sent, by device id. One not here is sent nothing.
  final Map<String, MidiSyncOutput> outputs;

  /// Whether the DIN output repeats what arrives at the DIN input.
  final bool thru;

  /// These settings with [source] in place of theirs.
  MidiSyncSettings withSource(MidiSyncSource? source) => MidiSyncSettings(
    source: source,
    followTransport: followTransport,
    stopLoopsOnLoss: stopLoopsOnLoss,
    outputs: outputs,
    thru: thru,
  );

  /// These settings with the given values changed.
  MidiSyncSettings copyWith({
    bool? followTransport,
    bool? stopLoopsOnLoss,
    Map<String, MidiSyncOutput>? outputs,
    bool? thru,
  }) => MidiSyncSettings(
    source: source,
    followTransport: followTransport ?? this.followTransport,
    stopLoopsOnLoss: stopLoopsOnLoss ?? this.stopLoopsOnLoss,
    outputs: outputs ?? this.outputs,
    thru: thru ?? this.thru,
  );

  /// The saved form.
  String encode() => jsonEncode({
    'source': switch (source) {
      null => null,
      (:final id, :final name) => {'id': id, 'name': name},
    },
    'followTransport': followTransport,
    'stopLoopsOnLoss': stopLoopsOnLoss,
    'outputs': {
      for (final MapEntry(key: id, value: output) in outputs.entries)
        id: {
          'name': output.name,
          'clock': output.clock,
          'playStop': output.playStop,
          'offsetMs': output.offsetMs,
        },
    },
    'thru': thru,
  });

  @override
  List<Object?> get props => [
    source,
    followTransport,
    stopLoopsOnLoss,
    outputs,
    thru,
  ];
}
