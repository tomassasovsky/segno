import 'package:equatable/equatable.dart';

/// A point-in-time reading of what a restart or shutdown has to respect.
///
/// Built by the host from live cubit/bloc state; the gate itself is a pure
/// function of this snapshot so tests own the predicate without a widget tree.
class PowerSnapshot extends Equatable {
  /// Creates a [PowerSnapshot].
  const new({
    this.takeInFlight = false,
    this.recording = false,
    this.recordingEnding = false,
    this.take,
    this.transferInFlight = false,
    this.updateInFlight = false,
    this.currentSessionName,
    this.automaticName = 'New session 1',
    this.sessionHasContent = true,
    this.unsaved = false,
    this.savedBefore = true,
  });

  /// A take that must not be discarded: capture, punch-tail, count-in, or
  /// a performance being recovered. Not a performance being recorded or
  /// saved: [recording], [recordingEnding].
  final bool takeInFlight;

  /// A performance is being recorded. It does not refuse: power off asks,
  /// then finishes and saves it first (SEG-275).
  final bool recording;

  /// A performance that just stopped is being saved, or its stems written.
  /// It refuses as [takeInFlight] does; a commit that has chosen to finish
  /// the recording waits for it instead.
  final bool recordingEnding;

  /// The folder of the performance [recording] and [recordingEnding] are
  /// about; null before the first of this run.
  final String? take;

  /// A write to a storage destination (export, backup, copy) or a USB eject
  /// is in progress: halting mid-write or mid-unmount is what the guard is
  /// for (accepted behaviour §7.8, "Transfers/eject guard it").
  final bool transferInFlight;

  /// An update is downloading or installing, online or from a USB drive.
  /// A reboot mid-install leaves the inactive slot half written, and one
  /// with an earlier build staged boots into that build.
  final bool updateInFlight;

  /// Open named session, or null when the save takes [automaticName].
  final String? currentSessionName;

  /// The name an unnamed session is saved under; by default the first one,
  /// on an empty catalog.
  final String automaticName;

  /// Whether the open session holds something a restart would lose without
  /// a session save: recorded audio, or a prepared or loaded backing setup.
  /// Everything else in a session (settings, FX chains, the mix, bindings)
  /// is already in the settings store and comes back at boot. An unnamed
  /// session without content restarts and halts with no session write.
  /// Defaults to true, so a snapshot that does not say keeps the save.
  final bool sessionHasContent;

  /// Whether a shutdown without saving would lose something: an unnamed
  /// session with content, a named one that was never written, or a saved one
  /// changed since.
  final bool unsaved;

  /// Whether a saved version of the session stays after a shutdown without
  /// saving.
  final bool savedBefore;

  @override
  List<Object?> get props => [
    takeInFlight,
    recording,
    recordingEnding,
    take,
    transferInFlight,
    updateInFlight,
    currentSessionName,
    automaticName,
    sessionHasContent,
    unsaved,
    savedBefore,
  ];
}

/// Why a restart or shutdown is refused.
enum PowerRefusal {
  /// A take is in flight.
  take,

  /// An update is downloading or installing.
  update,

  /// A storage write or a USB eject is in progress.
  transfer,
}

/// Pure gate: what refuses a restart or shutdown in [snapshot], or null when
/// it may proceed (saving first whenever the session holds anything to
/// save). A take comes first, then an update, then a transfer: a USB update
/// package's copy is both an update and a transfer, and reads as the update.
PowerRefusal? powerRefusal(PowerSnapshot snapshot) {
  if (snapshot.takeInFlight || snapshot.recordingEnding) {
    return PowerRefusal.take;
  }
  if (snapshot.updateInFlight) return PowerRefusal.update;
  if (snapshot.transferInFlight) return PowerRefusal.transfer;
  return null;
}
