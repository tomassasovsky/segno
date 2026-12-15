import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart'
    show InputMonitor, MonitorMode;

/// Why an instrument may not be heard, in the order the page says them
/// (the reference's `feedback`, `virtual-instruments.js`).
enum SilentReason {
  /// The engine could not start its last note; Retry sends it again (D6).
  audioFailed,

  /// This build has no such sound; choosing another repairs it (D6).
  soundUnavailable,

  /// Hear live is Off.
  monitoringOff,

  /// Its live monitor is muted in the Mixer.
  muted,

  /// Its live monitor reaches no output.
  noOutput,

  /// Hear live is Auto and no track fed by it is armed or recording.
  monitoringWaiting,

  /// Nothing plays it but the touch keyboard: no MIDI input, and no
  /// computer keys where a build has them.
  noController,

  /// Its MIDI device is not connected.
  disconnected,
}

/// Every reason [instrument] may be silent, in the page's order. The live
/// monitor reasons are one at most (Off, else muted, else no output, else
/// waiting). [autoOpen] is whether Auto opens the monitor now;
/// [computerKeys] is whether the build plays computer keys at all (not on
/// the appliance, D9).
List<SilentReason> silentReasons({
  required Instrument instrument,
  required InstrumentsState runtime,
  required InputMonitor monitor,
  required bool autoOpen,
  required bool computerKeys,
}) {
  final id = instrument.id;
  return [
    if (runtime.audioFailed.contains(id)) SilentReason.audioFailed,
    if (runtime.unavailable.contains(id)) SilentReason.soundUnavailable,
    if (monitor.mode == MonitorMode.off)
      SilentReason.monitoringOff
    else if (monitor.muted)
      SilentReason.muted
    else if (monitor.outputMask == 0)
      SilentReason.noOutput
    else if (monitor.mode == MonitorMode.auto && !autoOpen)
      SilentReason.monitoringWaiting,
    if (!instrument.midi.enabled && !(computerKeys && instrument.keys.enabled))
      SilentReason.noController,
    if (instrument.midi.enabled && runtime.disconnected.contains(id))
      SilentReason.disconnected,
  ];
}
