/// The looper's system-wide interaction mode: what a track press does,
/// wherever the press comes from (pedal footswitch, keyboard, or touch).
///
/// One mode for the whole system — the pedal's MODE footswitch, the keyboard's
/// `M`, and the on-screen mode chip all toggle this same state (owned by
/// `ControlCubit`), so a track press can never mean "record" on one surface and
/// "mute" on another. The pedal wire frame carries it as `PedalMode`.
enum InteractionMode {
  /// Track presses select and record/overdub; Stop mutes the selection.
  record,

  /// Track presses arm and mute/unmute; the transport plays the armed set.
  ///
  /// Named after the Sheeran Looper X manual's "Mute Mode" — the track-press
  /// action in this mode is mute toggling.
  mute,

  /// The FX face (pen 10/03, #1229): every switch but MODE and Bank runs its
  /// FX binding for the current bank, and an unbound track switch toggles
  /// its own track's Track-stage chain; the LEDs carry what each drives.
  ///
  /// Unbound Rec/Play, Stop, Undo and Clear are deliberately INERT — a stray
  /// stomp must never erase the set. MODE is the face's Exit, back to the
  /// mode FX was entered from; Bank pages, and its Hold arms performance
  /// recording.
  fx,

  /// Every switch but MODE and BANK runs whatever the Pedals setup assigned
  /// to it; an unassigned one does nothing at all (#763).
  ///
  /// The opposite of [fx] in one respect that matters: FX mode gives every
  /// unbound control a contextual default, so a stray stomp there still
  /// means something. Custom mode has no defaults to fall back to, which is
  /// what "fully user-defined" costs — and is why an unassigned switch is
  /// inert rather than guessing.
  ///
  /// MODE and BANK keep their jobs here as everywhere: MODE is the way out
  /// and BANK is the way to the other four track switches, and the binding
  /// model refuses to hold an assignment on either.
  custom,

  /// Foot-controlled track playback and live-input gain/mute.
  mixer,

  /// Foot-controlled independent track fades and their durations.
  fade,

  /// Foot-controlled per-track playback direction: each track pedal turns
  /// its track around at the current position.
  reverse,

  /// Foot-controlled Speed (#1179, pen 15): Undo plays the loop at its
  /// recorded speed and the track pedals at ½×, 2×, 4× and 8×, pitch
  /// following; the factor applies to every recorded track and stays on
  /// Exit.
  speed,

  /// Foot-controlled Transpose (#1179, Penpot page 11): the track pedals
  /// select tracks across both banks, Undo and Clear move the selection a
  /// semitone down and up (Hold resets it), and a held Rec/Play bypasses
  /// every track's Transpose, its pitch kept. Everything stays on Exit.
  transpose,

  /// Foot-controlled Quantize (SEG-306): the track pedals select tracks
  /// across both banks and pick the one Rec/Play works on, Undo and Clear
  /// move the selection to a coarser and a finer note value (Hold turns it
  /// off), and a held Rec/Play plays every track as played. The settings stay
  /// on Exit.
  quantize,

  /// Foot-controlled Tempo (SEG-293): Undo and Clear move the tempo 1 BPM
  /// down and up (Clear's Hold clears it), and the track pedals tap it, step
  /// through Hear click and Count-in, and halve it (Hold doubles it).
  /// Everything stays on Exit.
  tempo,

  /// Foot-controlled Peel: each track pedal removes its track's newest
  /// overdub layer, recoverable through Undo.
  peel,

  /// The foot Tuner: the track pedals pick the input to tune, Stop mutes it,
  /// Undo and Clear move the A4 reference (#1229). Never a boot mode.
  tuner,

  /// Foot-controlled Multiply (#1168, pen 16 screens 01-02): the track
  /// pedals select a recorded track, Clear doubles it and Undo stays Undo;
  /// Rec/Play keeps recording.
  multiply,

  /// Foot-controlled Divide (#1168, pen 16 screens 03-08): the track pedals
  /// select a recorded track, Undo keeps its first half (hold for Undo) and
  /// Clear its last half; Rec/Play keeps recording.
  divide,

  /// Foot-controlled Bounce (#1202): the track pedals pick the sources and
  /// then the destination, Rec/Play goes on and starts it, Stop goes back,
  /// Clear sets the tails and whether the sources stay, and Undo takes a
  /// whole Bounce back (hold for Redo). Never a boot mode.
  bounce,

  /// Foot-controlled Backing (SEG-60): the track pedals pick a backing file,
  /// four to a page, without interrupting the one playing; Rec/Play plays and
  /// pauses, Stop rewinds, Undo and Clear pick the file before and after
  /// (hold to jump 10 s), and Bank turns the page (hold for what happens at
  /// the end). Exit leaves the backing playing. Never a boot mode.
  backing,

  /// The Sessions face (#1910): it lists the saved sessions four to a
  /// page. A press on a track switch shows its session and a Hold opens it,
  /// Clear and Bank turn the page, Undo saves and a held Undo starts a new
  /// session; Rec/Play and Stop keep the transport.
  /// Never a boot mode.
  sessions;

  /// The persisted token for this mode. Derived from the member name, so a
  /// member rename changes the current stored identity.
  String get token => name;

  /// Whether this is one of the two length surfaces, Multiply or Divide.
  bool get isLength => this == multiply || this == divide;

  /// Whether this is one of the plate's two basic states, Record or Mute.
  /// Both play on the stage's track columns and share one bank; every other
  /// value is a foot mode with a view of its own.
  bool get isPlateState => this == record || this == mute;
}
