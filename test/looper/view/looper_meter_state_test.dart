import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart' show TrackState;
import 'package:segno/looper/view/looper_meter_state.dart';
import 'package:segno/theme/looper_theme.dart' show LooperMeterState;

void main() {
  group('looperMeterStateOf', () {
    test('muted wins over the underlying track state', () {
      expect(
        looperMeterStateOf(TrackState.playing, muted: true),
        LooperMeterState.muted,
      );
      expect(
        looperMeterStateOf(TrackState.recording, muted: true),
        LooperMeterState.muted,
      );
    });

    test('maps each track state when not muted', () {
      expect(
        looperMeterStateOf(TrackState.empty, muted: false),
        LooperMeterState.empty,
      );
      expect(
        looperMeterStateOf(TrackState.recording, muted: false),
        LooperMeterState.recording,
      );
      expect(
        looperMeterStateOf(TrackState.overdubbing, muted: false),
        LooperMeterState.overdubbing,
      );
      expect(
        looperMeterStateOf(TrackState.playing, muted: false),
        LooperMeterState.playing,
      );
      expect(
        looperMeterStateOf(TrackState.stopped, muted: false),
        LooperMeterState.stopped,
      );
    });
  });
}
