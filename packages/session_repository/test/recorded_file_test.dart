import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart' show HeldImage;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/src/recorded_file.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('recorded'));
  tearDown(() => dir.deleteSync(recursive: true));

  File write(Float32List samples) =>
      File('${dir.path}/take')
        ..writeAsBytesSync([9, 9, 9, 9, ...Uint8List.sublistView(samples), 7]);

  test('hands out the samples in blocks of whole frames', () async {
    final samples = Float32List.fromList([
      for (var i = 0; i < 2 * HeldImage.blockSamples + 6; i++) i / 3,
    ]);
    for (final channels in [1, 2]) {
      final sizes = <int>[];
      final read = <double>[];
      final recording = RecordedFile(
        write(samples).path,
        track: 0,
        lane: 0,
        offset: 4,
        frames: samples.length ~/ channels,
        channels: channels,
      );
      await for (final block in recording.blocks()) {
        sizes.add(block.length);
        read.addAll(block);
      }
      expect(read, samples);
      expect(sizes, [HeldImage.blockSamples, HeldImage.blockSamples, 6]);
    }
  });

  test('a file that ends early, or is gone, is a damaged recording', () {
    final file = write(Float32List.fromList([1, 2, 3]));
    final recording = RecordedFile(
      file.path,
      track: 2,
      lane: 1,
      offset: 4,
      frames: 5,
    );
    final damaged = throwsA(
      isA<SessionCorruptLayers>()
          .having((e) => e.channel, 'channel', 2)
          .having((e) => e.lane, 'lane', 1),
    );
    expect(recording.blocks().drain<void>(), damaged);
    file.deleteSync();
    expect(recording.blocks().drain<void>(), damaged);
  });
}
