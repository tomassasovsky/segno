/// Total and free bytes of the volume a take fills.
///
/// Free is the filesystem's available figure, not total minus used. Total is
/// the whole volume.
typedef CaptureVolumeSpace = ({int totalBytes, int freeBytes});

/// How far the offline render of a take's stems has got.
///
/// `done` is whether the render worker has finished, `progressPercent` runs
/// `0..100` and only rises, and `failed` means the finished render could not
/// use the take's manifest at all (missing, short, unparseable or invalid).
/// A failed render has no track results; it is not a per-track failure.
typedef StemRenderProgress = ({bool done, int progressPercent, bool failed});

/// One track's offline-render outcome.
///
/// `succeeded` covers both the track's dry and its wet stem: either failing
/// marks the track failed, while every other track still renders (partial
/// success).
typedef StemRenderStatus = ({int channel, bool succeeded});
