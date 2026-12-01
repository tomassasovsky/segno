import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart'
    show MockAudioEngine, VolumeSpace;
import 'package:storage_repository/system.dart';

void main() {
  group('engineVolumeSpace', () {
    test("reads the engine's total and free bytes", () {
      final engine = MockAudioEngine()
        ..volumeSpaceValue = const VolumeSpace(
          totalBytes: 65536,
          freeBytes: 4096,
        );
      expect(engineVolumeSpace(engine)('/data'), (
        totalBytes: 65536,
        freeBytes: 4096,
      ));
    });

    test('passes a platform that cannot answer through as null', () {
      final engine = MockAudioEngine()..volumeSpaceValue = null;
      expect(engineVolumeSpace(engine)('/data'), isNull);
    });
  });
}
