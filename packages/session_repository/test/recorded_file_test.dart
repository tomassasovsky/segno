import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart' show HeldImage;
import 'package:session_repository/src/recorded_file.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('recorded'));
  tearDown(() => dir.deleteSync(recursive: true));

  File write(Float32List samples) => File('${dir.path}/take')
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

  test('fails on a file that ends before its recording', () {
    final file = write(Float32List.fromList([1, 2, 3]));
    expect(
      RecordedFile(file.path, offset: 4, frames: 5).blocks().drain<void>(),
      throwsA(isA<FileSystemException>()),
    );
    file.deleteSync();
    expect(
      RecordedFile(file.path, offset: 4, frames: 3).blocks().drain<void>(),
      throwsA(isA<FileSystemException>()),
    );
  });
}
