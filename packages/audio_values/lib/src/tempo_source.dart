/// Where the current tempo came from (precedence:
/// `external > (manual | tapped, last writer wins) > derived`).
enum TempoSource {
  /// No tempo has ever been set; the tempo reads `0`.
  none,

  /// Set by typing a tempo (last writer wins against [tapped]).
  manual,

  /// Set by tapping (last writer wins against [manual]).
  tapped,

  /// Derived from a defining loop finalized with loop and tempo sync on. Goes
  /// with that loop: once every track is empty again the source is [none].
  derived,

  /// Set by the selected external MIDI clock.
  external,
}
