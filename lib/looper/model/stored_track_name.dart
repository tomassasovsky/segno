/// What `TracksCubit` STORES for a track nobody has renamed.
///
/// Storage, not a display string: it is what a fresh rig persists, and what
/// `EngineLocalizations.displayTrackName` recognises in order to hand back the
/// localized default instead. One definition, because three copies of the same
/// literal can silently disagree — the cubit's seed, the resolver's fallback
/// and the recogniser are all this.
String storedDefaultTrackName(int channel) => 'TRACK ${channel + 1}';
