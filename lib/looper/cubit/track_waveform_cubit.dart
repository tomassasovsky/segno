import 'dart:typed_data';

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';

/// One track's waveform for the Wave view.
///
/// [read] asks the repository on each rebuild of the row. The repository
/// keeps one copy per track and re-reads the engine only while the shape can
/// still be changing, so a playhead tick costs a lookup.
class TrackWaveformCubit({required LooperRepository repository})
    extends Cubit<int> {
  /// Creates a [TrackWaveformCubit] over [repository].
  this : super(0);

  final LooperRepository _repository = repository;

  /// The peaks from the last [read], empty until then.
  Float32List samples = Float32List(0);

  /// Loads track [channel]'s waveform, or clears it when [hasContent] is
  /// false.
  void read(int channel, {required bool hasContent}) {
    samples = hasContent
        ? _repository.readTrackWaveform(channel)
        : Float32List(0);
  }
}
