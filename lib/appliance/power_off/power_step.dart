/// The stages of the save before a restart or shutdown, in the order
/// `PowerCubit` runs them. The Saving face lists them and ticks each off as
/// it finishes; the Track display shows the current one.
enum PowerStep {
  /// The performance being recorded stops, and is whole on its drive. Only
  /// when one was being recorded.
  finishRecording,

  /// The transport stops.
  stopPlayback,

  /// The settings flush.
  saveSettings,

  /// The session file is written. Skipped when nothing is saved (an empty
  /// unnamed session).
  writeSession,

  /// The recording's stems and DAW project are written. Only with
  /// [finishRecording].
  renderStems,

  /// Storage writes and ejects settle, and the installer is asked once more.
  finishOnDisk,
}

/// What ends the performance being recorded before a restart or shutdown:
/// that one only, whatever is recorded after it. Both may be called again
/// after a failure.
class PowerRecording {
  /// Creates a [PowerRecording].
  const new({required this.take, required this.finish, required this.deliver});

  /// The recording's folder.
  final String take;

  /// Stops the recording and completes once it is whole on its drive; throws
  /// when it is not. Tells how long it is when it had stopped by itself, and
  /// null when this stopped it.
  final Future<Duration?> Function() finish;

  /// Completes once its stems are written, told their percent.
  final Future<void> Function(void Function(int percent) onProgress) deliver;
}

/// What a save that did not complete was doing.
enum PowerFailure {
  /// Writing the session, or the settings with it.
  session,

  /// Finishing the performance being recorded.
  recording,

  /// The performance being recorded is still being saved after
  /// `PowerCubit.recordingLimit`.
  recordingSlow,

  /// The USB drive the performance was going to is gone.
  recordingDrive,

  /// The performance's drive reported that it did not write all of it.
  recordingIncomplete;

  /// Whether the same steps can end better. Not when what is missing of the
  /// recording cannot come back.
  bool get canRetry => this != recordingDrive && this != recordingIncomplete;
}
