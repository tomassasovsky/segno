import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/record_length.dart';

/// Global record-behavior options applied to the [LooperRepository].
class RecordOptions extends Equatable {
  /// Creates a [RecordOptions].
  const new({
    this.recDub = false,
    this.autoLoopDetection = true,
    this.defaultLengthBars = 0,
    this.recordLengthReady = false,
    this.trackLengthPresetOverrides = const {},
    this.recordLengthMode = LooperMode.multi,
    this.recordLengthCaptureLocked = false,
  });

  /// When `true`, a record press finalizing a recording continues into overdub
  /// instead of playback (the second-press "rec/dub" mode).
  final bool recDub;

  /// Whether a first loop stopped early or late is trimmed to its
  /// beat (SEG-226). A setting of the device, not of the session.
  final bool autoLoopDetection;

  /// The default length preset for a defining recording (`0` = Auto, else
  /// `1..64` bars; accepted design, Length & quantize). Tracks follow it
  /// unless they carry their own override.
  final int defaultLengthBars;
  final bool recordLengthReady;
  final Map<int, int> trackLengthPresetOverrides;
  final LooperMode recordLengthMode;
  final bool recordLengthCaptureLocked;

  /// Whether a first loop can end where it is pressed: some track records with
  /// First loop length on Auto. Outside Multi a track can have a length of its
  /// own.
  bool get firstLoopCanBeAuto =>
      defaultLengthBars == 0 ||
      (recordLengthMode != LooperMode.multi &&
          trackLengthPresetOverrides.containsValue(0));

  /// Accepted future-recording presets, unavailable until initialized.
  RecordLengthSnapshot? get recordLengthSnapshot => recordLengthReady
      ? RecordLengthSnapshot(
          defaultBars: defaultLengthBars,
          trackOverrides: trackLengthPresetOverrides,
          mode: recordLengthMode,
          captureLocked: recordLengthCaptureLocked,
        )
      : null;

  /// Returns a copy with the given overrides.
  RecordOptions copyWith({
    bool? recDub,
    bool? autoLoopDetection,
    int? defaultLengthBars,
    bool? recordLengthReady,
    Map<int, int>? trackLengthPresetOverrides,
    LooperMode? recordLengthMode,
    bool? recordLengthCaptureLocked,
  }) => RecordOptions(
    recDub: recDub ?? this.recDub,
    autoLoopDetection: autoLoopDetection ?? this.autoLoopDetection,
    defaultLengthBars: defaultLengthBars ?? this.defaultLengthBars,
    recordLengthReady: recordLengthReady ?? this.recordLengthReady,
    trackLengthPresetOverrides:
        trackLengthPresetOverrides ?? this.trackLengthPresetOverrides,
    recordLengthMode: recordLengthMode ?? this.recordLengthMode,
    recordLengthCaptureLocked:
        recordLengthCaptureLocked ?? this.recordLengthCaptureLocked,
  );

  @override
  List<Object?> get props => [
    recDub,
    autoLoopDetection,
    defaultLengthBars,
    recordLengthReady,
    trackLengthPresetOverrides,
    recordLengthMode,
    recordLengthCaptureLocked,
  ];
}
