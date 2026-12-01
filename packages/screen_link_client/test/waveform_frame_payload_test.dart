import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:screen_link_client/src/main_screen_link.dart';

void main() {
  group('waveform frame diff', () {
    test('the first frame carries samples — nothing has been sent yet', () {
      final payload = waveformFramePayload(
        samples: Float32List.fromList([0.1, 0.2, 0.3]),
        progress: 0,
        selectedTrack: 'Drums',
        lastSent: null,
      );

      expect(payload.containsKey('samples'), isTrue);
    });

    test('an unchanged buffer is not re-sent, but progress still is', () {
      final peaks = Float32List.fromList([0.1, 0.2, 0.3]);
      final payload = waveformFramePayload(
        // A NEW list with the same contents: `readVisual` copies out of the
        // native buffer every call, so identity would never match and only
        // value equality can suppress anything.
        samples: Float32List.fromList([0.1, 0.2, 0.3]),
        progress: 0.5,
        selectedTrack: 'Drums',
        lastSent: peaks,
      );

      expect(
        payload.containsKey('samples'),
        isFalse,
        reason: 'steady playback re-shipped 512 unchanged floats',
      );
      expect(payload['progress'], 0.5);
      expect(payload['selectedTrack'], 'Drums');
    });

    test('a changed peak re-sends the buffer', () {
      final payload = waveformFramePayload(
        samples: Float32List.fromList([0.1, 0.9, 0.3]),
        progress: 0.5,
        selectedTrack: 'Drums',
        lastSent: Float32List.fromList([0.1, 0.2, 0.3]),
      );

      expect(payload.containsKey('samples'), isTrue);
    });

    test(
      'a resized buffer re-sends — a new session length is a new picture',
      () {
        final payload = waveformFramePayload(
          samples: Float32List.fromList([0.1, 0.2]),
          progress: 0,
          selectedTrack: '',
          lastSent: Float32List.fromList([0.1, 0.2, 0.3]),
        );

        expect(payload.containsKey('samples'), isTrue);
      },
    );
  });
}
