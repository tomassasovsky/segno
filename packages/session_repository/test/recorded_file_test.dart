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

  test('a file that ends early, or is gone, is a damaged recording', () async {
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
    await expectLater(recording.blocks().drain<void>(), damaged);
    file.deleteSync();
    await expectLater(recording.blocks().drain<void>(), damaged);
  });

  // An open file keeps a USB drive from being taken out.
  test('leaves no file open', () async {
    int open() => Directory('/dev/fd').listSync().length;
    final samples = Float32List(HeldImage.blockSamples + 1);
    RecordedFile recording(int frames) => RecordedFile(
      write(samples).path,
      track: 0,
      lane: 0,
      offset: 4,
      frames: frames,
    );
    final before = open();
    for (var i = 0; i < 20; i++) {
      await recording(samples.length).blocks().drain<void>();
      await recording(samples.length).blocks().first; // given up half way
      await expectLater(
        recording(samples.length + 9).blocks().drain<void>(),
        throwsA(isA<SessionCorruptLayers>()),
      );
    }
    expect(open(), lessThan(before + 10));
  }, testOn: '!windows');
}
