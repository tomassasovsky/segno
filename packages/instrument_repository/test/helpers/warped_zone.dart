import 'package:ableton_preset/ableton_preset.dart';

/// What a zone stores to be warped in [mode]: the sample's first half second
/// is one beat.
Map<String, StoredValue> warpStored({
  int mode = 0,
  int resolution = 6,
  int repeat = 1,
  num envelope = 100,
  List<num> onsets = const [],
  int numerator = 4,
  int denominator = 4,
}) => {
  for (final MapEntry(:key, :value) in {
    'IsWarped': true,
    'WarpMode': mode,
    'TransientResolution': resolution,
    'TransientLoopMode': repeat,
    'TransientEnvelope': envelope,
    'Onsets/HasUserOnsets': onsets.isNotEmpty,
    'TimeSignature/TimeSignatures/RemoteableTimeSignature/Numerator': numerator,
    'TimeSignature/TimeSignatures/RemoteableTimeSignature/Denominator':
        denominator,
    'WarpMarkers/WarpMarker.0/SecTime': 0,
    'WarpMarkers/WarpMarker.0/BeatTime': 0,
    'WarpMarkers/WarpMarker.1/SecTime': 0.5,
    'WarpMarkers/WarpMarker.1/BeatTime': 1,
    for (final (i, time) in onsets.indexed)
      'Onsets/UserOnsets/OnsetEvent.$i/Time': time,
  }.entries)
    'SampleWarpProperties/$key': StoredValue('$value'),
};
