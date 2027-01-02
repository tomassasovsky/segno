import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:test/test.dart';

void main() {
  group(ServedTake, () {
    ServedTake take({int bytes = 1024}) => ServedTake(
      sampleRate: 48000,
      files: [
        ServedFile(
          name: 'stems/wet/track_1.wav',
          path: '/data/takes/secret-place/stems/wet/track_1.wav',
          bytes: bytes,
          etag: '"1024-1"',
          frames: 256,
        ),
      ],
    );

    test('lists its files without their place on the console', () {
      expect(
        take().toReply(),
        const TakeFilesReply(
          sampleRate: 48000,
          files: [
            TakeFileInfo(
              name: 'stems/wet/track_1.wav',
              bytes: 1024,
              etag: '"1024-1"',
              frames: 256,
            ),
          ],
        ),
      );
      expect(
        CompanionCodec.encode(take().toReply()),
        isNot(contains('secret-place')),
      );
    });

    test('is another one when a file changed', () {
      expect(take(), take());
      expect(take(), isNot(take(bytes: 2048)));
    });
  });

  group(PeaksReply, () {
    test('is equal by its picture or its reason', () {
      expect(PeaksReady(Uint8List(2)), PeaksReady(Uint8List(2)));
      expect(PeaksReady(Uint8List(2)), isNot(PeaksReady(Uint8List(3))));
      expect(
        const PeaksRefused(RouteReason.playing),
        isNot(const PeaksRefused(RouteReason.notFound)),
      );
    });
  });
}
