import 'dart:async';

/// What a [YieldingRead] reads a volume for; the Storage page names it.
enum ReadPurpose {
  /// Listing the Live device presets on the volume (SEG-109).
  presetScan,

  /// Looking for a copy of a session's recording, or copying it (SEG-58).
  audioCopy,

  /// Listing the audio files on the volume (SEG-225).
  audioList,
}

/// A read of a removable volume that gives way to its eject, from
/// `StorageRepository.beginYieldingRead`.
///
/// Unlike a [HeldLease](package:storage_repository/storage_repository.dart)
/// it never refuses an eject: an eject of its volume completes
/// [stopRequested], waits for the reader to [release], and only then asks
/// the helper to unmount, so the unmount never finds the reader holding a
/// file or a folder there. The volume going, or no longer being readable,
/// completes [stopRequested] too.
class YieldingRead {
  /// Creates a [YieldingRead]; `StorageRepository.beginYieldingRead` is the
  /// only caller.
  new({
    required this.generation,
    required this.purpose,
    required this._onRelease,
  });

  /// The volume generation read.
  final int generation;

  /// What for.
  final ReadPurpose purpose;

  final void Function(YieldingRead read) _onRelease;
  final _stop = Completer<void>();
  final _released = Completer<void>();

  /// Completes when the reader must stop: release as soon as nothing on the
  /// volume is open any more.
  Future<void> get stopRequested => _stop.future;

  /// Whether the reader has been asked to stop.
  bool get isStopRequested => _stop.isCompleted;

  /// Whether the read still holds its volume.
  bool get isHeld => !_released.isCompleted;

  /// Completes once the reader let go.
  Future<void> get released => _released.future;

  /// The repository's side: asks the reader to stop.
  void requestStop() {
    if (!_stop.isCompleted) _stop.complete();
  }

  /// Ends the read. Idempotent.
  void release() {
    if (_released.isCompleted) return;
    _released.complete();
    _onRelease(this);
  }
}
