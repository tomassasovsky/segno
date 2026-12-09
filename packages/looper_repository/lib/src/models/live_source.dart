import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/looper_values.dart';

/// What a source index is (#1197).
enum LiveSourceKind {
  /// A channel of the open interface.
  device,

  /// An instrument slot that holds an instrument.
  instrument,

  /// An instrument slot whose instrument was removed while a lane still
  /// routes it: its name labels what was recorded from it, it renders
  /// silence, and no new route may name it.
  removedInstrument,
}

/// One source a lane or a live monitor can name: a device channel, or an
/// instrument slot (`kInstrumentSourceBase + slot`).
///
/// Device channels carry no name here: what the player calls a jack belongs
/// to the device's input names. An instrument carries its own name and its
/// id, which bindings store so they follow the instrument and not the slot.
class LiveSource extends Equatable {
  /// A channel of the open interface.
  const new device(this.source)
    : kind = LiveSourceKind.device,
      instrument = null,
      name = '';

  /// Instrument slot [slot], holding the instrument [instrument] called
  /// [name].
  const new instrument({
    required int slot,
    required String this.instrument,
    required this.name,
  }) : source = kInstrumentSourceBase + slot,
       kind = LiveSourceKind.instrument;

  /// Instrument slot [slot], whose instrument called [name] was removed while
  /// a lane still routes it.
  const new removedInstrument({required int slot, required this.name})
    : source = kInstrumentSourceBase + slot,
      kind = LiveSourceKind.removedInstrument,
      instrument = null;

  /// The source index.
  final int source;

  /// What the source is.
  final LiveSourceKind kind;

  /// The instrument's id, for [LiveSourceKind.instrument] only.
  final String? instrument;

  /// The instrument's name (the removed one's, for a removed instrument);
  /// empty for a device channel.
  final String name;

  /// The instrument slot, or null for a device channel.
  int? get slot =>
      kind == LiveSourceKind.device ? null : source - kInstrumentSourceBase;

  /// Whether a new route may name this source.
  bool get isAvailable => kind != LiveSourceKind.removedInstrument;

  @override
  List<Object?> get props => [source, kind, instrument, name];
}

/// Whether [sources] can be the looper's instrument sources
/// (`LooperRepository.setInstrumentSources`): instruments and removed
/// instruments only, each inside the instrument slots, no slot twice.
bool areInstrumentSources(List<LiveSource> sources) {
  final slots = <int>{};
  for (final source in sources) {
    if (source.kind == LiveSourceKind.device ||
        source.source < kInstrumentSourceBase ||
        source.source >= kMaxSources ||
        !slots.add(source.source)) {
      return false;
    }
  }
  return true;
}
