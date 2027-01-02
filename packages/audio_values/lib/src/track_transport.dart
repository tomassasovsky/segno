/// How a stopped track starts again (SEG-201).
enum TrackStart {
  /// At once, in phase with the loop.
  immediate,

  /// On the loop's next top, from the track's own beginning.
  aligned,
}

/// How a track stops when it is stopped alone (Track stop).
enum TrackStop {
  /// At once.
  now,

  /// At the end of the pass it plays.
  end,

  /// Faded out.
  fade,
}

/// What STOP does to the selected track in Tracks mode (SEG-201).
enum StopInTracks {
  /// Mutes it, so it runs on in silence.
  mute,

  /// Stops it.
  stop,
}
