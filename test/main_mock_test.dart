import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/main_mock.dart';
import 'package:segno_engine/segno_engine.dart' show MockAudioEngine;

void main() {
  group('mockStartConfig', () {
    test("is the mock engine's deterministic default", () {
      expect(
        mockStartConfig(MockAudioEngine()),
        const EngineConfig(
          sampleRate: 48000,
          bufferFrames: 128,
          inputChannels: 18,
          outputChannels: 20,
          playbackDeviceId: 'mock-interface',
          captureDeviceId: 'mock-interface',
        ),
      );
    });

    test('a repository over the mock engine starts on it', () {
      final engine = MockAudioEngine();
      final repository = LooperRepository(
        engine: engine,
        ticker: const Stream<void>.empty(),
      );
      addTearDown(repository.dispose);
      expect(repository.startEngine(mockStartConfig(engine)).isOk, isTrue);
    });
  });
}
