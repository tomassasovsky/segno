import 'package:looper_repository/looper_repository.dart';

/// Why [transport] has no beat to snap to; null while it has one. Off tempo
/// sync comes first, since no other mode brings the beat back.
MissingBeat? missingBeatOf(TransportState transport) {
  if (!transport.syncTempo) return MissingBeat.tempoSyncOff;
  return switch (transport.looperMode) {
    LooperMode.free => MissingBeat.free,
    LooperMode.song => MissingBeat.song,
    LooperMode.multi || LooperMode.sync || LooperMode.band => null,
  };
}
