import 'dart:async';
import 'dart:typed_data';

/// How far in from each side of the Track display's panel the visible area
/// starts, in whole panel pixels.
typedef PanelInsets = ({int left, int top, int right, int bottom});

/// The main screen's end of the screen link to the readout on the Track
/// display (the 7"): showing and hiding the readout and pushing to it what
/// it draws. The appliance's is `ScreenLinkMain`; the macOS dev host, which
/// has no Track display, uses [NoopMainScreenLink].
///
/// Everything crosses as the wire's plain maps. What they mean belongs to
/// the readout repository, which encodes and decodes them. What the readout
/// sends back arrives on broadcast streams that deliver synchronously, while
/// the message is being handled.
abstract interface class MainScreenLink {
  /// Shows the readout (idempotent).
  ///
  /// Returns `true` once the readout is reachable, or `false` if it did not
  /// announce itself within the timeout, so the caller can surface the
  /// failure instead of degrading silently.
  Future<bool> open();

  /// Hides the readout (idempotent).
  Future<void> close();

  /// Sends a waveform frame (the selected track's loop peaks and its
  /// playhead [progress] in `0..1`) to the open readout; no-op if closed.
  ///
  /// [samples] are omitted only after their delivery is acknowledged.
  /// Identical samples need not cross the link again: the readout retains
  /// the acknowledged shape while samples-free frames move its playhead.
  ///
  /// The returned future completes when the frame has been delivered, and
  /// **with an error when it never landed**. Frames are produced by events,
  /// not by a timer, so on a rig that is not moving there is no next frame
  /// to heal a lost one: a caller must re-request one on that error or the
  /// second screen keeps whatever it last drew.
  Future<void> pushWaveform(
    Float32List samples,
    double progress,
    String selectedTrack,
  );

  /// Pushes the performance readout map, but ONLY when it differs from the
  /// last one pushed.
  ///
  /// The waveform rides the engine poll because its playhead moves with it;
  /// the readout does not. Diffing here is what keeps a playing loop from
  /// re-serialising eight track records sixty times a second across an
  /// engine boundary.
  ///
  /// The returned future completes when the readout has been delivered, and
  /// **with an error when it never landed**. Callers that keep a change gate
  /// of their own in front of this must clear it on that error, or a readout
  /// that was built once and dropped in flight is never rebuilt and the
  /// second screen holds stale facts for the rest of the set.
  Future<void> pushReadout(Map<String, Object?> readout);

  /// Draws the Track display in the high-contrast colours while [on]. It
  /// holds whether or not the display is open, and through its restarts.
  void setHighContrast({required bool on});

  /// Each time the readout announces it is up — and therefore that it is
  /// holding NOTHING.
  ///
  /// Both send diffs (here and in any gate the caller keeps in front of
  /// this) are beliefs about what the second screen already shows, so a
  /// readout that comes back without this side closing it invalidates them.
  /// The link drops its own; this is how the caller hears about it and
  /// drops the one the link cannot reach.
  Stream<void> get windowReady;

  /// Shows a touch calibration [target] on the Track display, a point in its
  /// normalized coordinates, with [label] saying which step it is; a `null`
  /// [target] ends calibration there. Returns `false` when the Track display
  /// cannot be reached, so there is nothing to calibrate.
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  });

  /// Shows the step that finds the part of the Track display the metal leaves
  /// visible, with its line at [area]. [showCalibrationTarget] replaces it, or
  /// ends calibration there. Returns `false` when the Track display cannot be
  /// reached.
  Future<bool> showCalibrationArea(PanelInsets area);

  /// Each time a player moves a side of the visible area on the Track
  /// display: the area it makes.
  Stream<PanelInsets> get calibrationAreas;

  /// Each answer to the visible area's question on the Track display: `true`
  /// goes on to the touch targets, `false` cancels.
  Stream<bool> get calibrationAnswers;

  /// Each tap on the Track display while it shows a calibration target, as a
  /// point in its normalized coordinates.
  Stream<({double x, double y})> get calibrationTaps;

  /// Each time a player touches the readout.
  Stream<void> get windowActivity;

  /// Asks the readout whether it draws, for the boot health gate (#976):
  /// `true` once it has rasterized its first frame and answered.
  Future<bool> ping();
}

/// A link to no readout: tests, and the macOS dev host, which has no Track
/// display.
class NoopMainScreenLink implements MainScreenLink {
  @override
  void setHighContrast({required bool on}) {}

  @override
  Stream<void> get windowReady => const Stream.empty();

  @override
  Stream<void> get windowActivity => const Stream.empty();

  @override
  Stream<({double x, double y})> get calibrationTaps => const Stream.empty();

  @override
  Future<bool> open() async => true;

  @override
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) async => false;

  @override
  Future<bool> showCalibrationArea(PanelInsets area) async => false;

  @override
  Stream<PanelInsets> get calibrationAreas => const Stream.empty();

  @override
  Stream<bool> get calibrationAnswers => const Stream.empty();

  @override
  Future<void> close() async {}

  @override
  Future<void> pushReadout(Map<String, Object?> readout) async {}

  @override
  Future<bool> ping() async => false;

  @override
  Future<void> pushWaveform(
    Float32List samples,
    double progress,
    String selectedTrack,
  ) async {}
}

/// The `waveform` payload for one frame, given the [lastSent] peaks.
///
/// Progress and the track label ride every frame — the playhead is what
/// actually moves. The peaks ride only when they differ from [lastSent]:
/// through plain playback the loop-indexed peak buffer stands still, and
/// re-sending it would copy 2 KB, pack it and cross the screen link
/// thirty times a second to redraw the same shape. Comparing the floats
/// in-process is far cheaper than shipping them.
///
/// A `null` [lastSent] is never equal to anything: nothing has been sent yet,
/// so the frame must carry samples to seed the window.
///
/// Pure so the diff can be proven without a second engine.
Map<String, Object?> waveformFramePayload({
  required Float32List samples,
  required double progress,
  required String selectedTrack,
  required Float32List? lastSent,
}) => {
  if (!_sameSamples(samples, lastSent)) 'samples': samples,
  'progress': progress,
  'selectedTrack': selectedTrack,
};

bool _sameSamples(Float32List a, Float32List? b) {
  if (b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
