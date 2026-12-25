/// The engine's answer to a command.
enum EngineResult {
  /// The call succeeded.
  ok,

  /// A null handle or invalid argument was supplied.
  invalid,

  /// A start was called while already running.
  alreadyRunning,

  /// A call required a running engine but it was stopped.
  notRunning,

  /// The audio device failed to initialise or start.
  device,

  /// A plugin's bus topology is not a stereo (or mono-adaptable) effect. The
  /// insert is rejected with no partial slot created.
  unsupported,

  /// A requested allocation, or a loop at a requested tempo, would exceed
  /// engine capacity.
  capacity,

  /// Recovering history would violate the current looper mode's loop lengths.
  modeMismatch,

  /// History recovery must wait for a pending engine operation to settle.
  notReady,

  /// A punch-in on a reversed track: overdub is unavailable while Reverse is
  /// on.
  reversed,

  /// A record or punch-in while Speed is not 1x, or a punch-in on a
  /// transposed track.
  transformed,

  /// An audio file over the 15-minute backing cap.
  tooLong,

  /// The tracks selected for a render share no common cycle within the cap.
  noCommonCycle,

  /// A render source's material changed after the render froze it.
  tracksChanged,

  /// A note or sustain for an instrument slot with no patch.
  noInstrument,

  /// A patch index this engine build does not define.
  unknownPatch,

  /// A reopen that keeps material would have cleared the recorded loops:
  /// nothing was cleared and the device is closed again.
  wouldClear,

  /// A tempo edit while an external MIDI clock owns the tempo.
  externalClock,

  /// A change of the clock source while a track records, overdubs or is
  /// armed, or a count-in runs.
  syncLocked;

  /// Whether this result represents success.
  bool get isOk => this == EngineResult.ok;
}
