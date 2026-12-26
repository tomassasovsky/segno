/// Typed failures a performance-recording operation can raise, so callers can
/// present a human-readable, localized message instead of a raw `toString()`
/// (mirrors `session_repository`'s own `SessionException` family — this
/// package can't import that one, so the shape is deliberately duplicated,
/// not shared).
sealed class PerformanceException implements Exception {
  const new();
}

/// A capture rename targeted a name whose folder [slug] already exists.
/// Captures never silently overwrite, so the caller must pick another name.
class PerformanceNameCollision extends PerformanceException {
  /// Creates a [PerformanceNameCollision] for the colliding [slug].
  const new({required this.slug});

  /// The folder slug (the sanitized name) that already exists.
  final String slug;

  @override
  String toString() => 'a capture named "$slug" already exists';
}

/// A recording could not be deleted or renamed because a take is being
/// recorded, finalized or rendered: any of them may be writing into a bundle.
class PerformanceCaptureBusy extends PerformanceException {
  /// Creates a [PerformanceCaptureBusy].
  const new();

  @override
  String toString() => 'a take is being recorded or rendered';
}

/// The take in [dir] is not whole on its drive, so nothing may switch off
/// over it (`PerformanceRepository.confirmTake`). What was written of it is
/// kept.
class PerformanceTakeNotSaved extends PerformanceException {
  /// Creates a [PerformanceTakeNotSaved] for the take in [dir].
  const new(
    this.dir, {
    this.driveLost = false,
    this.writeFailed = false,
    this.moved = false,
  });

  /// The take's directory.
  final String dir;

  /// Whether the USB drive it was being recorded to went away.
  final bool driveLost;

  /// Whether the drive reported that it did not write all of the take.
  final bool writeFailed;

  /// Whether the take is no longer in [dir]: it was renamed or deleted, or
  /// another one has the folder.
  final bool moved;

  @override
  String toString() =>
      'the take in $dir is not saved'
      '${driveLost
          ? ': its drive is gone'
          : moved
          ? ': it is no longer there'
          : ''}';
}

/// The `Saved audio` folder already holds a file named [name]. A save never
/// replaces one.
class SavedAudioNameTaken extends PerformanceException {
  /// Creates a [SavedAudioNameTaken] for [name].
  const new(this.name);

  /// The name that is taken.
  final String name;

  @override
  String toString() => 'saved audio named "$name" already exists';
}

/// Internal storage has too little room for a file to be saved.
class SavedAudioNoSpace extends PerformanceException {
  /// Creates a [SavedAudioNoSpace].
  const new();

  @override
  String toString() => 'not enough space to save the audio';
}

/// The take in [dir] has no rendered stems, so
/// `PerformanceRepository.writeDawProject` did not replace its project with
/// one that has none.
class StemsNotRendered implements Exception {
  /// Creates a [StemsNotRendered] for the take in [dir].
  const new(this.dir);

  /// The take's directory.
  final String dir;

  @override
  String toString() => 'StemsNotRendered: $dir has no stems/stems.json';
}
